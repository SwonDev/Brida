//! Un panel vivo: el terminal espejo, la rejilla que lo dibuja y las superficies nativas del programa (la conversación de OMP).
//!
//! El orden de cada fotograma y el montaje de las superficies siguen a `app/tern-player/src/pane.rs` de Tern (MIT, Stencil
//! Labs, Inc.), que reproduce grabaciones; aquí además contesta al programa y atiende el teclado, el ratón y el tamaño.

use std::{cell::RefCell, rc::Rc};

use brida_terminal_protocolo::{colores::Colores, estado};
use serde_json::{Value, json};
use stencil_kit::{Theme, ThemePack};
use stencil_math::{Size, Vec2};
use stencil_term::{
    Config, Event, Inbox, Key, Link, Mods, RevealAt, Screen, SurfaceClock, SurfaceEnv, SurfaceId,
    SurfaceMode, Terminal,
};
use stencil_termview::{Align, Cover, Grid, GridHandle, Options, Target, TermAction};
use stencil_ui::{Document, Plugin, Preferences, Sheet, Tag, sheet, text::LineHeight};
use stencil_window::Doc;
use tern_surface::{
    Chat, ChatWidth, Env, Hosts, Intro, Output, Place, Tags, View, view::TAB_WIDTH,
};

use crate::{
    aspecto::Aspecto,
    buscar::{Busqueda, Hallazgo},
};

const HOJA: Sheet = sheet!("brida-panel.css", "../estilos/panel.css");
/// El tema de Tern sin su letra de emojis: macOS ya trae la suya.
static TEMA: ThemePack = ThemePack {
    emoji: None,
    ..stencil_theme_geist::GEIST
};
/// Letra del terminal y de la conversación (px), a su tamaño normal. Se agranda todo el documento, no solo ella.
const LETRA: u16 = 13;
/// Margen alrededor de las celdas (px).
pub(crate) const MARGEN: f32 = 10.0;
/// La celda de esa letra hasta que la rejilla mide la suya (px).
pub(crate) const CELDA: (f64, f64) = (7.8, 17.0);
/// Vueltas de dibujo y ajuste por fotograma, como Tern.
const VUELTAS: usize = 3;

/// Lo más que un programa puede pedir copiar. Más que eso no se puede leer antes de decir que sí.
const COPIA: usize = 1 << 20;

/// Lo que el panel pide a la app: nada de esto lo hace el motor por su cuenta.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Suceso {
    Titulo(String),
    /// Qué dice el programa que está haciendo, como lo lee la app: ver [`estado::en_linea`].
    Estado(String),
    Campana,
    /// La persona ha copiado.
    Copiar(String),
    /// El programa quiere escribir en el portapapeles (OSC 52): la app decide.
    ProgramaCopia(String),
    /// La persona ha pulsado un enlace.
    Abrir(String),
    /// Menú contextual en este punto; dice si hay algo seleccionado.
    Menu {
        x: i32,
        y: i32,
        seleccion: bool,
    },
    /// La persona ha pedido pegar con el ratón.
    PedirPegar,
}

/// La configuración del terminal espejo: el portapapeles del Mac no se lee nunca desde un programa.
pub(crate) fn configuracion(historial: usize, nativo: bool, colores: &Colores) -> Config {
    let mut config = Config {
        scrollback_lines: historial,
        surfaces: nativo,
        theme: colores.tema(),
        ..Config::default()
    };
    config.clipboard.write_clipboard = true;
    config.clipboard.read_clipboard = false;
    config.clipboard.read_clipboard_ask = false;
    config
}

struct Montada {
    clave: SurfaceId,
    vista: View,
    /// Ocupa todo el panel (un programa a pantalla completa).
    cubre: bool,
    mostrado: u64,
    ajustada: Option<(f32, f32)>,
    /// Último fotograma del programa ya confirmado.
    vista_seq: u64,
    remarcar: bool,
}

#[derive(Default)]
struct Superficies {
    montadas: Vec<Montada>,
    avanza: bool,
    /// Columnas y celda que el programa conoce.
    contado: Option<(SurfaceId, u16, (u32, u32))>,
    /// Su programa ha acabado: ni relojes ni animaciones, que lo harían parecer en marcha y pedirían fotogramas sin fin.
    quietas: bool,
}

pub(crate) struct Panel {
    ui: Document,
    term: Rc<RefCell<Terminal>>,
    rejilla: GridHandle,
    superficies: Superficies,
    oscuro: bool,
    nativo: bool,
    foco: bool,
    sucio: bool,
    sucesos: Rc<RefCell<Vec<Suceso>>>,
    titulo: String,
    busqueda: Busqueda,
    /// Las formas de aviso del programa ya entregadas en esta vuelta, para no repetir la campana.
    campana: bool,
}

impl Panel {
    pub(crate) fn nuevo(
        pantalla: Screen,
        enlace: impl Link + 'static,
        buzon: &Inbox,
        aspecto: &Aspecto,
        medida: Size,
        escala: f32,
    ) -> Self {
        <stencil_effects::Effects as Plugin>::register();
        <stencil_kit::Kit as Plugin>::register();
        <stencil_markdown_view::Markdown as Plugin>::register();
        let mut ui = Document::new();
        <stencil_markdown_view::Markdown as Plugin>::install(&mut ui);
        stencil_kit::install(&mut ui, &[&TEMA, &stencil_theme_geist::PRODUCT]);
        stencil_kit::add_sheets(&mut ui, stencil_markdown_view::SHEETS);
        // OMP dibuja sus iconos con ella.
        stencil_termview::add_symbols(&mut ui.fonts);
        stencil_kit::add_sheets(&mut ui, &[stencil_termview::SHEET]);
        stencil_kit::add_sheets(&mut ui, tern_surface::SHEETS);
        stencil_kit::add_sheets(&mut ui, &[HOJA]);
        ui.set_viewport(medida.w, medida.h, escala);

        let el = ui.create(Tag::Div);
        ui.add_class(el, "bt-panel");
        let cuerpo = ui.body();
        ui.append(cuerpo, el);

        let mut term = Terminal::remote(pantalla, enlace, buzon);
        term.set_surface_clock(SurfaceClock::realtime_since(std::time::Instant::now()));
        let term = Rc::new(RefCell::new(term));
        let rejilla = GridHandle::mount(&mut ui, el, Rc::clone(&term) as _);
        rejilla.with_grid(&mut ui, |rejilla, ui| {
            rejilla.set_options(
                ui,
                Options {
                    padding: Vec2::splat(MARGEN),
                    line_height: LineHeight::Normal,
                    bold_is_bright: true,
                    smooth_scroll: true,
                    ..Options::default()
                },
            );
            rejilla.set_font(ui, LETRA);
        });

        let sucesos: Rc<RefCell<Vec<Suceso>>> = Rc::default();
        let destino = Rc::clone(&sucesos);
        ui.on_action::<TermAction>(rejilla.root(), move |_, accion| {
            let suceso = match accion {
                // Un clic suelto selecciona o coloca el cursor: abrir pide ⌘.
                TermAction::OpenUrl { mods, .. } | TermAction::OpenHyperlink { mods, .. }
                    if !mods.primary =>
                {
                    return true;
                }
                TermAction::OpenUrl { url, .. } | TermAction::OpenHyperlink { url, .. } => {
                    Suceso::Abrir(url.clone())
                }
                TermAction::Menu(menu) => Suceso::Menu {
                    x: menu.x as i32,
                    y: menu.y as i32,
                    seleccion: menu.selected,
                },
                TermAction::RequestPaste => Suceso::PedirPegar,
                _ => return false,
            };
            destino.borrow_mut().push(suceso);
            true
        });

        let mut panel = Self {
            ui,
            term,
            rejilla,
            superficies: Superficies::default(),
            oscuro: aspecto.oscuro,
            nativo: false,
            foco: false,
            sucio: true,
            sucesos,
            titulo: String::new(),
            busqueda: Busqueda::default(),
            campana: false,
        };
        panel.aspecto(aspecto);
        panel.rejilla.focus(&mut panel.ui);
        panel
    }

    pub(crate) fn documento(&mut self) -> &mut Document {
        &mut self.ui
    }

    /// Cambia la pantalla entera: lo que manda la sesión al conectar.
    pub(crate) fn sustituir(
        &mut self,
        pantalla: Screen,
        enlace: impl Link + 'static,
        buzon: &Inbox,
        nativo: bool,
    ) {
        self.nativo = nativo;
        for m in std::mem::take(&mut self.superficies.montadas) {
            drop(m.vista.unmount(&mut self.ui));
            if !m.cubre {
                self.rejilla
                    .with_grid(&mut self.ui, |rejilla, ui| rejilla.drop_block(ui, m.clave));
            }
        }
        self.superficies = Superficies::default();
        self.rejilla.with_grid(&mut self.ui, Grid::reset);
        let mut term = Terminal::remote(pantalla, enlace, buzon);
        term.set_surface_clock(SurfaceClock::realtime_since(std::time::Instant::now()));
        *self.term.borrow_mut() = term;
        self.entorno();
        self.poner_titulo();
        // Volver a una sesión enseña lo que ya decía, sin contarlo como novedad.
        let dicho = estado::actual(self.term.borrow().screen());
        self.sucesos.borrow_mut().push(Suceso::Estado(dicho));
        self.sucio = true;
    }

    /// El programa ha acabado: se lee lo último que dijo y deja de estar «trabajando».
    pub(crate) fn acabar(&mut self) {
        while self.leer() {}
        self.term.borrow_mut().screen_mut().program_exited();
        self.leer();
        self.superficies.quietas = true;
        self.sucio = true;
    }

    fn poner_titulo(&mut self) {
        let titulo = limpiar(self.term.borrow().title(), 200);
        if titulo != self.titulo {
            self.titulo.clone_from(&titulo);
            self.sucesos.borrow_mut().push(Suceso::Titulo(titulo));
        }
    }

    pub(crate) fn aspecto(&mut self, aspecto: &Aspecto) {
        let oscuro = aspecto.oscuro;
        self.oscuro = oscuro;
        aspecto.poner(&mut self.ui);
        self.term
            .borrow_mut()
            .screen_mut()
            .rebase_theme(aspecto.colores().tema());
        let tema = if oscuro { Theme::Dark } else { Theme::Light };
        tema.apply(&mut self.ui);
        let preferencias = self.ui.preferences();
        self.ui.set_preferences(Preferences {
            dark: oscuro,
            ..preferencias
        });
        self.entorno();
        self.sucio = true;
    }

    fn entorno(&self) {
        let reducir = self.ui.preferences().reduce_motion;
        self.term
            .borrow_mut()
            .screen_mut()
            .set_surface_env(SurfaceEnv {
                enabled: self.nativo,
                dark: self.oscuro,
                reduce_motion: reducir,
                ..SurfaceEnv::default()
            });
    }

    pub(crate) fn foco(&mut self, foco: bool) {
        self.foco = foco;
        let _avisado = self.term.borrow_mut().focus(foco);
        self.sucio = true;
    }

    pub(crate) fn visible(&mut self, visible: bool) {
        self.term.borrow_mut().set_visible(visible);
        self.sucio = true;
    }

    /// Lee lo que ha llegado de la sesión. Devuelve si queda más de lo que cabe en un fotograma.
    pub(crate) fn leer(&mut self) -> bool {
        let mut term = self.term.borrow_mut();
        self.sucio |= term.pump();
        let sucesos = term.events();
        let queda = term.backlogged();
        drop(term);
        for suceso in sucesos {
            self.atender(suceso);
        }
        queda
    }

    fn atender(&mut self, suceso: Event) {
        match suceso {
            Event::Bell if !self.campana => {
                self.campana = true;
                self.sucesos.borrow_mut().push(Suceso::Campana);
            }
            Event::TitleChanged { .. } => self.poner_titulo(),
            Event::Status(cambio) => {
                let dicho = estado::en_linea(cambio.record.as_ref(), cambio.entered);
                self.sucesos.borrow_mut().push(Suceso::Estado(dicho));
            }
            Event::ClipboardWrite { data, .. } => {
                let texto = data
                    .into_iter()
                    .find(|(tipo, _)| tipo.starts_with("text/plain"))
                    .map(|(_, bytes)| bytes);
                let texto = texto.filter(|b| b.len() <= COPIA);
                if let Some(texto) = texto.and_then(|b| String::from_utf8(b).ok()) {
                    // Solo la última: quien pide copiar sin parar no deja una pregunta por cada vez.
                    let mut sucesos = self.sucesos.borrow_mut();
                    sucesos.retain(|s| !matches!(s, Suceso::ProgramaCopia(_)));
                    sucesos.push(Suceso::ProgramaCopia(texto));
                }
            }
            _ => {}
        }
    }

    /// Si hay salida o cambios sin dibujar.
    pub(crate) const fn pendiente(&self) -> bool {
        self.sucio
    }

    pub(crate) fn sucesos(&mut self) -> Vec<Suceso> {
        self.campana = false;
        std::mem::take(&mut self.sucesos.borrow_mut())
    }

    /// Copia lo seleccionado: las celdas o, si no hay, el texto de la conversación.
    pub(crate) fn copiar(&mut self) -> bool {
        self.rejilla
            .with(&mut self.ui, |rejilla, ui, term| {
                rejilla.copy(ui, term.as_deref())
            })
            .unwrap_or(false)
    }

    pub(crate) fn seleccionar_todo(&mut self) {
        self.rejilla.with(&mut self.ui, |rejilla, ui, term| {
            term.is_some_and(|term| rejilla.select_all(ui, term))
        });
    }

    pub(crate) fn pegar(&mut self, texto: &str, otros: Vec<(String, Vec<u8>)>) {
        self.term.borrow_mut().paste(texto, otros);
    }

    /// Si el programa entiende pegados que no son texto (una imagen). A los demás no les llegaría nada.
    pub(crate) fn admite_formatos(&self) -> bool {
        self.term.borrow().screen().paste_events()
    }

    /// Busca y salta: ver [`Busqueda::buscar`]. Devuelve cuál se mira, desde 1, y cuántos hay.
    pub(crate) fn buscar(&mut self, texto: &str, paso: i32) -> (u32, u32) {
        let hallado = {
            let mut term = self.term.borrow_mut();
            self.busqueda.buscar(&mut term, texto, paso)
        };
        let (busqueda, superficies) = (&mut self.busqueda, &mut self.superficies);
        self.rejilla.with(&mut self.ui, |rejilla, ui, term| {
            let Some(term) = term else { return };
            let (celdas, nodo) = match &hallado {
                Some(Hallazgo::Celdas(fila, columna, cuantas)) => {
                    (Some((*fila, *columna, *cuantas)), None)
                }
                Some(Hallazgo::Nodo { clave, hit, .. }) => (None, Some((*clave, hit))),
                None => (None, None),
            };
            rejilla.set_hit(ui, term, celdas);
            for m in &mut superficies.montadas {
                let suyo = nodo.filter(|(clave, _)| *clave == m.clave);
                m.vista.set_hit(ui, suyo.map(|(_, hit)| hit.clone()));
            }
            let Some(hallado) = &hallado else { return };
            let destino = match hallado {
                Hallazgo::Celdas(fila, ..) => Some(Target::Row(*fila)),
                Hallazgo::Nodo { clave, fila, hit } => {
                    // Si está dibujado se salta al medirlo; si no, primero se acerca a donde se calcula que está.
                    busqueda.pendiente = Some(*clave);
                    let vista = superficies.montadas.iter().find(|m| m.clave == *clave);
                    let lejos = vista.filter(|m| m.vista.rect(ui, &hit.id).is_none());
                    let sitio = lejos.and_then(|m| {
                        m.vista
                            .offset(ui, term.screen().surfaces().get(*clave)?, &hit.id)
                    });
                    lejos.map(|_| {
                        sitio.map_or(Target::Row(*fila), |(top, h)| Target::Block {
                            key: *clave,
                            top,
                            h,
                        })
                    })
                }
            };
            if let Some(destino) = destino {
                rejilla.reveal(ui, term, destino, Align::Third);
            }
        });
        self.sucio = true;
        self.busqueda.cuenta()
    }

    /// Suelta las imágenes que no se están viendo. Al volver a ellas se descodifican otra vez.
    pub(crate) fn soltar_imagenes(&mut self) {
        for m in &self.superficies.montadas {
            m.vista.release_idle_images(&mut self.ui);
        }
    }

    pub(crate) fn limpiar_pantalla(&mut self) {
        self.term.borrow_mut().clear();
    }

    pub(crate) fn secreto(&mut self, si: bool) {
        self.rejilla.with_grid(&mut self.ui, |rejilla, ui| {
            rejilla.set_password_input(ui, si)
        });
    }

    /// Columnas y filas, para las pruebas.
    pub(crate) fn medida(&self) -> (u16, u16) {
        let term = self.term.borrow();
        (term.screen().cols(), term.screen().rows())
    }

    /// Cuántas superficies nativas hay montadas.
    pub(crate) fn nativas(&self) -> usize {
        self.superficies.montadas.len()
    }
}

/// Un título llega de un programa: sin caracteres de control, marcas de dirección ni los iconos privados de su letra, y corto.
fn limpiar(texto: &str, tope: usize) -> String {
    let vale = |c: &char| {
        !c.is_control()
            && !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{e000}'..='\u{f8ff}' | '\u{f0000}'..)
    };
    texto
        .chars()
        .filter(vale)
        .take(tope)
        .collect::<String>()
        .trim()
        .to_owned()
}

/// El entorno con el que se dibujan las superficies.
#[derive(Clone, Copy)]
struct Vista {
    oscuro: bool,
    foco: bool,
}

impl Vista {
    fn env<'a>(
        self,
        superficies: &'a stencil_term::Surfaces,
        (celda, avance): (Size, f32),
        ahora: f64,
        reducir: bool,
    ) -> Env<'a> {
        let letra = f32::from(LETRA);
        Env {
            surfaces: superficies,
            dark: self.oscuro,
            reduce_motion: reducir,
            font: letra,
            ui_font: letra,
            cell: celda,
            advance: avance,
            now: ahora,
            visible: true,
            sized_headings: false,
            theme_markdown: false,
            split_diffs: false,
            tab_width: TAB_WIDTH,
            fold_work: false,
            fold_finished: false,
            expand_thoughts: false,
            thought_lines: 1,
            wrap_code: true,
            chat: Chat::default(),
            focused: self.foco,
            fold_unfocused: false,
            window_focused: self.foco,
            phone: false,
            compact: false,
            caption: Default::default(),
            place: Place::default(),
            dir: "",
            tags: Tags::default(),
            chat_width: ChatWidth::default(),
            intro: Intro::default(),
            settings_window: false,
            native_editing: true,
            markdown_composer: false,
            plain_links: false,
            // Un bloque de código que llega por la salida de un programa no se ejecuta con un clic.
            run_code: false,
            native_output: true,
            images: None,
            images_version: 0,
            attach: false,
            draft_editor: false,
            web: None,
        }
    }
}

fn celda(rejilla: &Grid, pantalla: &Screen) -> (Size, f32) {
    rejilla.cell().map_or_else(
        || {
            let c = pantalla.cell_size();
            (Size::new(c.width as f32, c.height as f32), c.width as f32)
        },
        |c| (c.size(), c.advance()),
    )
}

impl Superficies {
    /// Monta las superficies nuevas, quita las que ya no están y pone al día las demás.
    fn sincronizar(
        &mut self,
        ui: &mut Document,
        rejilla: &mut Grid,
        term: &Terminal,
        vista: Vista,
    ) {
        let pantalla = term.screen();
        let superficies = pantalla.surfaces();
        let chat = Chat::default();
        rejilla.set_underlap(chat.underlap());
        rejilla.set_docking(chat.docking());
        let mut i = 0;
        while i < self.montadas.len() {
            let clave = self.montadas[i].clave;
            let cubre = superficies
                .get(clave)
                .map(|s| s.mode() == SurfaceMode::Screen);
            if cubre == Some(self.montadas[i].cubre) {
                i += 1;
                continue;
            }
            let ida = self.montadas.swap_remove(i);
            drop(ida.vista.unmount(ui));
            if !ida.cubre {
                rejilla.drop_block(ui, clave);
            }
        }
        let cubierta = superficies
            .live()
            .is_some_and(|s| s.mode() == SurfaceMode::Screen);
        rejilla.set_cover(ui, if cubierta { Cover::On } else { Cover::Off });
        let celda = celda(rejilla, pantalla);
        let ultima = superficies
            .iter()
            .rfind(|s| s.mode() != SurfaceMode::Screen)
            .map(stencil_term::Surface::key);
        let (mut suelo, mut hueco) = (None, None);
        let reducir = self.quietas || ui.preferences().reduce_motion;
        for superficie in superficies.iter() {
            let clave = superficie.key();
            let cubre = superficie.mode() == SurfaceMode::Screen;
            if !self.montadas.iter().any(|m| m.clave == clave) {
                let (main, dock, layer) = if cubre {
                    (rejilla.cover(), rejilla.cover(), rejilla.cover())
                } else {
                    (rejilla.block(ui, clave), rejilla.dock(), rejilla.layer())
                };
                let mut nueva = View::mount(ui, Hosts { main, dock, layer });
                nueva.pace(true);
                self.montadas.push(Montada {
                    clave,
                    vista: nueva,
                    cubre,
                    mostrado: 0,
                    ajustada: None,
                    vista_seq: 0,
                    remarcar: false,
                });
            }
            let Some(m) = self.montadas.iter_mut().find(|m| m.clave == clave) else {
                continue;
            };
            let env = vista.env(superficies, celda, ui.now, reducir);
            m.remarcar |= m.vista.sync(ui, superficie, &env);
            if ultima == Some(clave) {
                suelo = m.vista.floor(ui, superficie);
                hueco = m.vista.slot(ui);
            }
        }
        // El método de entrada compone en la caja que tiene el cursor: la de la conversación, si la hay.
        let viva = superficies.live().map(stencil_term::Surface::key);
        let marcado = rejilla.composition(ui).cloned();
        for m in &mut self.montadas {
            m.vista
                .compose(ui, marcado.as_ref().filter(|_| Some(m.clave) == viva));
        }
        self.sujetar(ui, rejilla);
        rejilla.set_floor(suelo);
        rejilla.set_slot(hueco);
    }

    fn sujetar(&self, ui: &mut Document, rejilla: &mut Grid) {
        self.montadas
            .iter()
            .filter(|m| !m.cubre)
            .for_each(|m| m.vista.hold_fold(ui, rejilla));
    }

    /// Ajusta las superficies a lo que se acaba de maquetar. Devuelve si hay que volver a dibujar la rejilla.
    fn ajustar(
        &mut self,
        ui: &mut Document,
        rejilla: &mut Grid,
        term: &Terminal,
        vista: Vista,
        movidas: bool,
    ) -> bool {
        let superficies = term.screen().surfaces();
        let celda = celda(rejilla, term.screen());
        let reducir = self.quietas || ui.preferences().reduce_motion;
        let mut marcas = false;
        for m in &mut self.montadas {
            let Some(superficie) = superficies.get(m.clave) else {
                continue;
            };
            let medida = if m.cubre {
                None
            } else {
                rejilla.block_view(m.clave)
            };
            if !movidas || medida != m.ajustada {
                let env = vista.env(superficies, celda, ui.now, reducir);
                m.remarcar |= m.vista.fit(ui, superficie, &env);
            }
            if !m.cubre
                && (m.remarcar || medida != m.ajustada)
                && let Some(nuevas) = m.vista.marks(ui, superficie)
            {
                rejilla.set_marks(m.clave, nuevas);
                marcas = true;
            }
            m.remarcar = false;
            m.ajustada = medida;
        }
        marcas
    }

    /// Pone el campo del método de entrada sobre el cursor de la conversación, para que los candidatos salgan ahí.
    fn cursor(&self, ui: &mut Document, rejilla: &mut Grid, term: &Terminal) {
        let viva = term
            .screen()
            .surfaces()
            .live()
            .map(stencil_term::Surface::key);
        let vista = self
            .montadas
            .iter()
            .find(|m| Some(m.clave) == viva)
            .map(|m| &m.vista);
        let caret = vista.and_then(|v| v.caret(ui));
        let secreto = caret.is_some() && vista.is_some_and(View::secret);
        rejilla.set_caret(ui, caret);
        ui.set_secret(rejilla.input(), secreto);
    }

    /// Ya dibujado: confirma los fotogramas (sin eso el programa se para al segundo) y reparte lo que pidió la persona.
    fn contestar(
        &mut self,
        ui: &mut Document,
        rejilla: &mut Grid,
        term: &mut Terminal,
        sucesos: &RefCell<Vec<Suceso>>,
    ) {
        let mut eventos: Vec<Value> = Vec::new();
        let mut revelar = Vec::new();
        let mut teclas = Vec::new();
        let mut escrito = String::new();
        for m in &mut self.montadas {
            let Some(superficie) = term.screen().surfaces().get(m.clave) else {
                continue;
            };
            let (abierta, seq) = (superficie.is_open(), superficie.seq());
            let interactiva = abierta && superficie.mode() != SurfaceMode::Block;
            if let Some(r) = superficie.reveal()
                && r.serial > m.mostrado
            {
                m.mostrado = r.serial;
                revelar.push((m.clave, r.id.clone(), None, r.at));
            }
            if seq > m.vista_seq {
                m.vista_seq = seq;
                if abierta {
                    let clave = m.clave;
                    term.respond(|p| p.surface_rendered(clave, seq));
                }
            }
            for salida in m.vista.take() {
                match salida {
                    Output::Event(evento) if interactiva => eventos.push(evento),
                    Output::Typed(texto) if interactiva => escrito.push_str(&texto),
                    Output::Escape if interactiva => teclas.push(Key::Escape),
                    Output::Press(pulsadas) if interactiva => teclas.extend(pulsadas),
                    Output::Reveal { id, span, at } => revelar.push((m.clave, id, span, at)),
                    Output::Copy { text, .. } => sucesos.borrow_mut().push(Suceso::Copiar(text)),
                    Output::Open { target, mods } if mods.primary => {
                        sucesos.borrow_mut().push(Suceso::Abrir(target));
                    }
                    // Visores, notas, ejecutar código y lo demás son de la app de Tern: aquí no hacen nada.
                    _ => {}
                }
            }
        }
        let pantalla = term.screen();
        let c = pantalla.cell_size();
        if let Some(viva) = pantalla.surfaces().live() {
            let ahora = Some((viva.key(), pantalla.cols(), (c.width, c.height)));
            if self.contado != ahora {
                self.contado = ahora;
                eventos.push(json!({
                    "ev": "resize", "sf": viva.id(), "cols": pantalla.cols(),
                    "cell": {"w": c.width, "h": c.height}, "visible": true,
                }));
            }
        }
        if !escrito.is_empty() {
            term.write(escrito.as_bytes());
        }
        for tecla in teclas {
            term.press(tecla, Mods::EMPTY);
        }
        if !eventos.is_empty() {
            term.respond(|p| eventos.iter().for_each(|e| p.surface_event(e)));
        }
        for (clave, id, tramo, donde) in revelar {
            let Some(m) = self.montadas.iter().find(|m| m.clave == clave && !m.cubre) else {
                continue;
            };
            let Some(superficie) = term.screen().surfaces().get(clave) else {
                continue;
            };
            let Some((alto, h)) = m.vista.offset(ui, superficie, &id) else {
                continue;
            };
            let (top, h) = tramo.map_or((alto, h), |(en, h)| (alto + en, h));
            let alinear = match donde {
                RevealAt::Start => Align::Start,
                RevealAt::End => Align::End,
                RevealAt::Nearest => Align::Nearest,
            };
            rejilla.reveal(ui, term, Target::Block { key: clave, top, h }, alinear);
        }
    }

    /// Avanza relojes y animaciones. Devuelve si hace falta el siguiente fotograma.
    fn avanzar(&mut self, ui: &mut Document) -> bool {
        if self.quietas {
            self.avanza = false;
            return false;
        }
        let ahora = ui.now;
        let proximo = self
            .montadas
            .iter_mut()
            .filter_map(|m| m.vista.tick(ui, ahora))
            .reduce(f64::min);
        self.avanza = proximo.is_some_and(|t| t <= ahora);
        let Some(proximo) = proximo else { return false };
        if !self.avanza {
            ui.wake_at(proximo);
            return false;
        }
        let Some(en) = ui
            .frame_policy()
            .next_tick(stencil_ui::anim::AnimClass::Repaint, ahora)
        else {
            return true;
        };
        ui.wake_at(en);
        false
    }
}

impl Doc for Panel {
    fn ui(&mut self) -> &mut Document {
        &mut self.ui
    }

    fn tick(&mut self, _ahora: f64) -> bool {
        let vista = Vista {
            oscuro: self.oscuro,
            foco: self.foco,
        };
        let sucio = std::mem::take(&mut self.sucio);
        let foco = self.foco;
        self.rejilla
            .with(&mut self.ui, |rejilla, ui, term| {
                let Some(term) = term else { return false };
                if sucio {
                    self.superficies.sincronizar(ui, rejilla, term, vista);
                    rejilla.draw(ui, term);
                }
                let mas = rejilla.tick(ui, Some(&mut *term), foco);
                self.superficies.sincronizar(ui, rejilla, term, vista);
                mas | self.superficies.avanzar(ui)
            })
            .unwrap_or(false)
    }

    fn app_frame_pending(&self) -> bool {
        self.superficies.avanza
            || self
                .superficies
                .montadas
                .iter()
                .any(|m| m.vista.window_pending(&self.ui))
    }

    fn fit(&mut self, _ahora: f64) -> bool {
        let vista = Vista {
            oscuro: self.oscuro,
            foco: self.foco,
        };
        let sucesos = Rc::clone(&self.sucesos);
        self.rejilla.with(&mut self.ui, |rejilla, ui, term| {
            let Some(term) = term else { return };
            let ajuste = rejilla.fit(ui, term);
            if let Some(medida) = ajuste.resize {
                medida.apply(term);
            }
            self.superficies.sujetar(ui, rejilla);
            if ajuste.resize.is_some() || ajuste.draw || !rejilla.laid_out(ui) {
                rejilla.draw(ui, term);
            }
            let mut dibujar = self.superficies.ajustar(ui, rejilla, term, vista, false);
            let mut vueltas = 0;
            while !rejilla.laid_out(ui) || dibujar {
                if vueltas == VUELTAS {
                    let ahora = ui.now;
                    ui.wake_at(ahora);
                    break;
                }
                vueltas += 1;
                rejilla.draw(ui, term);
                dibujar = self.superficies.ajustar(ui, rejilla, term, vista, true);
            }
            for m in self.superficies.montadas.iter().filter(|m| !m.cubre) {
                if m.vista.take_fold_settled() {
                    rejilla.follow_at_end(ui, term);
                }
            }
            if let Some(clave) = self.busqueda.pendiente
                && let Some(m) = self.superficies.montadas.iter().find(|m| m.clave == clave)
                && let Some((top, h)) = m.vista.hit_offset()
            {
                self.busqueda.pendiente = None;
                let destino = Target::Block { key: clave, top, h };
                rejilla.reveal(ui, term, destino, Align::Third);
            }
            self.superficies.cursor(ui, rejilla, term);
            self.superficies.contestar(ui, rejilla, term, &sucesos);
        });
        false
    }

    fn preferences(&mut self, sistema: Preferences) -> Preferences {
        Preferences {
            dark: self.oscuro,
            ..sistema
        }
    }
}

/// La caja del cursor de texto, para colocar la ventana de candidatos del método de entrada.
pub(crate) fn cursor(ui: &Document) -> Option<[f32; 4]> {
    ui.input().caret().map(|c| [c.x, c.y, c.w, c.h])
}

#[cfg(test)]
mod pruebas {
    use super::limpiar;

    #[test]
    fn el_titulo_no_engana() {
        assert_eq!(limpiar("ok\u{202e}exe.\u{7}txt\n", 200), "okexe.txt");
        assert_eq!(limpiar("\u{f0eb} FARO", 200), "FARO");
        assert_eq!(limpiar("canción 中文", 200), "canción 中文");
        assert_eq!(limpiar(&"a".repeat(500), 200).len(), 200);
    }
}
