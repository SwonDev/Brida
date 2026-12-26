//! La vida de una sesión: quién la mira, qué se le manda y cuándo acaba.

use std::{
    io::{self, BufReader, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
        mpsc::{self, Receiver, Sender},
    },
    thread,
    time::{Duration, Instant},
};

use brida_terminal_protocolo::{Aviso, Informe, Medida, Motivo, Peticion, VERSION, estado};
use stencil_term::{CellSize, SurfaceEnv, Tee, Terminal};

use crate::{carpeta::identidad, firma::Rol, procesos};

/// Lo que puede deberle un panel que no lee. A partir de ahí deja de recibir la salida y, cuando se pone al día, recibe la pantalla
/// entera.
const ATRASO: usize = 16 << 20;
/// Cada cuánto se mira si el programa pide una contraseña, que no avisa.
const REPASO: Duration = Duration::from_millis(250);
/// Cada cuánto se comprueba que aún se puede volver a la sesión.
pub(crate) const RONDA: Duration = Duration::from_secs(5);
/// Lo que espera un programa ya acabado a que alguien lea lo que dijo: al primer panel, si falló nada más abrirse, y a que los
/// conectados reciban lo que se les debe.
pub(crate) const DESPEDIDA: Duration = Duration::from_secs(10);
/// Lo que se aguanta sin la Brida que la abrió. Al actualizarse falta un momento; si no vuelve, es que la han tirado a la papelera.
const SIN_BRIDA: Duration = Duration::from_secs(600);
/// El código de un programa al que se ha mandado acabar: el que daría un intérprete para SIGHUP.
const ACABADO: i32 = 129;

/// Un panel conectado: su cola de avisos y lo que aún no ha leído.
struct Panel {
    id: usize,
    rol: Rol,
    /// Recibe la salida. Antes de la pantalla entera no: la vería dos veces.
    al_dia: bool,
    /// Ha saludado: es la vista de Brida, y no quien solo pregunta.
    mira: bool,
    cola: Sender<Arc<Vec<u8>>>,
    atraso: Arc<AtomicUsize>,
    conexion: UnixStream,
}

impl Panel {
    fn mandar(&self, mensaje: &Arc<Vec<u8>>) {
        self.atraso.fetch_add(mensaje.len(), Ordering::Relaxed);
        // Si ya no está, su hilo de lectura avisará.
        let _ = self.cola.send(Arc::clone(mensaje));
    }

    fn debe(&self) -> usize {
        self.atraso.load(Ordering::Relaxed)
    }

    /// Le queda algo por recibir y sigue ahí: el hilo que le escribe, que guarda la otra copia de la cuenta, acaba si se ha ido.
    fn le_falta(&self) -> bool {
        Arc::strong_count(&self.atraso) > 1 && self.debe() > 0
    }

    /// Le dice por qué se le deja de atender. Lo que haya en su cola sale antes de cerrar.
    fn despedir(self, motivo: Motivo) {
        self.mandar(&en_bytes(&Aviso::Adios(motivo)));
        // Lo que escriba ya no cuenta.
        drop(self.conexion.shutdown(Shutdown::Read));
    }
}

pub(crate) enum Suceso {
    /// El programa escribió o terminó.
    Programa,
    /// Alguien de la cuenta se ha conectado; nada, si no es de Brida.
    Conexion(UnixStream, Option<Rol>),
    Peticion(usize, Peticion),
    Adios(usize),
}

/// El mensaje entero, o nada si pasa del tope del protocolo. Solo pueden pasar las imágenes, los adjuntos y la pantalla que los lleva.
fn en_bytes(aviso: &Aviso) -> Arc<Vec<u8>> {
    let mut bytes = Vec::new();
    // Escribir en memoria no falla por otra cosa, y si falla no ha escrito nada.
    let _ = aviso.enviar(&mut bytes);
    Arc::new(bytes)
}

fn aplicar(term: &mut Terminal, medida: Medida) {
    let celda = CellSize::new(
        u32::from(medida.celda_ancho.max(1)),
        u32::from(medida.celda_alto.max(1)),
    );
    term.resize_pixels(medida.columnas, medida.filas, celda);
}

fn atender(
    conexion: UnixStream,
    id: usize,
    rol: Rol,
    sucesos: Sender<Suceso>,
) -> io::Result<Panel> {
    let (cola, avisos) = mpsc::channel::<Arc<Vec<u8>>>();
    let atraso = Arc::new(AtomicUsize::new(0));
    let mut salida = conexion.try_clone()?;
    let pendiente = Arc::clone(&atraso);
    thread::spawn(move || {
        for mensaje in avisos {
            if salida.write_all(&mensaje).is_err() {
                break;
            }
            pendiente.fetch_sub(mensaje.len(), Ordering::Relaxed);
        }
        let _ = salida.shutdown(Shutdown::Both);
    });
    let entrada = conexion.try_clone()?;
    thread::spawn(move || {
        let mut entrada = BufReader::new(entrada);
        while let Ok(peticion) = Peticion::recibir(&mut entrada) {
            if sucesos.send(Suceso::Peticion(id, peticion)).is_err() {
                return;
            }
        }
        let _ = sucesos.send(Suceso::Adios(id));
    });
    Ok(Panel {
        id,
        rol,
        al_dia: false,
        mira: false,
        cola,
        atraso,
        conexion,
    })
}

/// Cuenta a los paneles que el programa ha acabado y espera a que lo reciban todo.
fn despedir(paneles: &[Panel], codigo: i32) -> i32 {
    let mensaje = en_bytes(&Aviso::Fin(codigo));
    paneles
        .iter()
        .filter(|p| p.mira)
        .for_each(|p| p.mandar(&mensaje));
    let desde = Instant::now();
    while desde.elapsed() < DESPEDIDA && paneles.iter().any(|p| p.mira && p.le_falta()) {
        thread::sleep(Duration::from_millis(10));
    }
    codigo
}

/// Acaba el programa y espera a que ya no esté: SIGHUP y, si no hace caso, SIGKILL. El terminal también lo manda al soltarse, pero
/// desde un hilo que moriría con este proceso.
fn acabar(term: Terminal) {
    let programa = term.child_pid().and_then(|p| libc::pid_t::try_from(p).ok());
    drop(term);
    if let Some(programa) = programa
        && !procesos::se_va(programa, Duration::from_secs(2))
    {
        procesos::mandar(programa, libc::SIGKILL);
        procesos::se_va(programa, Duration::from_secs(2));
    }
}

/// Dónde se puede volver a una sesión y qué Brida lo haría.
pub(crate) struct Sitio {
    pub(crate) socket: PathBuf,
    pub(crate) carpeta: PathBuf,
    suyo: Option<(u64, u64)>,
    /// La app que lleva este ayudante. Nada, si no va dentro de una.
    brida: Option<PathBuf>,
    falta_desde: Option<Instant>,
}

impl Sitio {
    pub(crate) fn nuevo(socket: PathBuf, carpeta: PathBuf, ayudante: Option<&Path>) -> Self {
        let brida = ayudante
            .and_then(|a| a.ancestors().nth(3))
            .filter(|app| app.extension().is_some_and(|e| e == "app"));
        Self {
            suyo: identidad(&socket).ok().flatten(),
            socket,
            carpeta,
            brida: brida.map(Path::to_owned),
            falta_desde: None,
        }
    }

    /// Si el socket sigue siendo el de esta sesión. Si no se puede mirar, no se sabe: nada.
    pub(crate) fn es_suyo(&self) -> Option<bool> {
        self.suyo?;
        Some(identidad(&self.socket).ok()? == self.suyo)
    }

    /// Nadie podrá volver a ella: ya no está su socket, o hace rato que no está la app.
    fn perdido(&mut self, ahora: Instant) -> bool {
        if self.brida.as_ref().is_none_or(|app| app.exists()) {
            self.falta_desde = None;
        } else {
            let desde = *self.falta_desde.get_or_insert(ahora);
            if ahora.duration_since(desde) >= SIN_BRIDA {
                return true;
            }
        }
        self.es_suyo() == Some(false)
    }
}

/// Mantiene el programa hasta que termina y devuelve su código.
pub(crate) fn mantener(
    mut term: Terminal,
    nativo: bool,
    sitio: &mut Sitio,
    sucesos: &Receiver<Suceso>,
    entrada: &Sender<Suceso>,
) -> i32 {
    let mut paneles: Vec<Panel> = Vec::new();
    let mut siguiente = 0;
    let mut secreto = false;
    let mut ronda = Instant::now();
    let mut vista = false;
    let mut acabado: Option<Instant> = None;
    loop {
        let suceso = sucesos.recv_timeout(if paneles.is_empty() && acabado.is_none() {
            RONDA
        } else {
            REPASO
        });
        match suceso {
            Ok(Suceso::Conexion(conexion, rol)) => {
                siguiente += 1;
                if let Ok(panel) = atender(
                    conexion,
                    siguiente,
                    rol.unwrap_or(Rol::Ayudante),
                    entrada.clone(),
                ) {
                    if rol.is_some() {
                        paneles.push(panel);
                    } else {
                        panel.despedir(Motivo::Ajeno);
                    }
                }
            }
            Ok(Suceso::Peticion(id, peticion)) => {
                let Some(aqui) = paneles.iter().position(|p| p.id == id) else {
                    continue;
                };
                match peticion {
                    Peticion::Quien => paneles[aqui].mandar(&en_bytes(&Aviso::Informe(Informe {
                        version: VERSION,
                        carpeta: sitio.carpeta.clone(),
                        estado: estado::actual(term.screen()),
                    }))),
                    Peticion::Terminar => {
                        acabar(term);
                        return despedir(&paneles, ACABADO);
                    }
                    // Ya se presentó al conectar.
                    Peticion::Respuesta(_) => {}
                    // Lo demás es manejar el programa: solo Brida, y solo la de esta versión.
                    _ if paneles[aqui].rol != Rol::App => {
                        paneles.swap_remove(aqui).despedir(Motivo::Ajeno);
                    }
                    Peticion::OtraVersion => {
                        paneles.swap_remove(aqui).despedir(Motivo::OtraVersion);
                    }
                    Peticion::Saludo { medida, oscuro } => {
                        term.screen_mut().set_surface_env(SurfaceEnv {
                            enabled: nativo,
                            dark: oscuro,
                            ..SurfaceEnv::default()
                        });
                        aplicar(&mut term, medida);
                        term.set_visible(true);
                        paneles[aqui].mira = true;
                        vista = true;
                        // Una sesión tiene un solo tamaño y un solo teclado: la enseña quien la abrió el último.
                        while let Some(otro) = paneles.iter().position(|p| p.mira && p.id != id) {
                            paneles.swap_remove(otro).despedir(Motivo::AbiertaEnOtro);
                        }
                    }
                    // Quien no ha saludado no tiene pantalla en la que escribir.
                    _ if !paneles[aqui].mira => {}
                    // Una respuesta de interfaz para un programa que ya no lee tecla a tecla acabaría escrita en el intérprete.
                    Peticion::Escribir(bytes)
                        if bytes.starts_with(b"\x1b_tsp;") && lee_por_lineas(&term) => {}
                    // Sin borrar los que haya puesto el programa.
                    Peticion::Colores(colores) => term.screen_mut().rebase_theme(colores.tema()),
                    Peticion::Escribir(bytes) => term.write(&bytes),
                    Peticion::Medir(medida) => aplicar(&mut term, medida),
                    Peticion::Pegar(texto, otros) => term.paste(&texto, otros),
                    Peticion::Limpiar => term.clear(),
                }
            }
            Ok(Suceso::Adios(id)) => {
                paneles.retain(|p| p.id != id);
                if !paneles.iter().any(|p| p.mira) {
                    // Sin nadie mirando, los fotogramas se dan por vistos: el programa no se queda esperando.
                    term.set_visible(false);
                }
            }
            Ok(Suceso::Programa) | Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => return -1,
        }

        repartir(&mut term, nativo, secreto, &mut paneles);
        let ahora = paneles.iter().any(|p| p.mira) && term.password_input();
        if ahora != secreto {
            secreto = ahora;
            let mensaje = en_bytes(&Aviso::Secreto(secreto));
            paneles
                .iter()
                .filter(|p| p.al_dia)
                .for_each(|p| p.mandar(&mensaje));
        }
        if let Some(codigo) = term.exit_status() {
            let desde = *acabado.get_or_insert_with(Instant::now);
            let al_dia = paneles.iter().all(|p| !p.mira || p.al_dia);
            if vista && al_dia || desde.elapsed() > DESPEDIDA {
                return despedir(&paneles, codigo);
            }
        }
        if !paneles.iter().any(|p| p.mira) && ronda.elapsed() > RONDA {
            ronda = Instant::now();
            if sitio.perdido(ronda) {
                acabar(term);
                return ACABADO;
            }
        }
    }
}

/// Lee lo que ha escrito el programa y lo manda a quien mira. Quien se retrasa demasiado se queda sin salida hasta ponerse al día, y
/// entonces recibe la pantalla entera, igual que quien acaba de llegar.
fn repartir(term: &mut Terminal, nativo: bool, secreto: bool, paneles: &mut [Panel]) {
    // Sin los archivos que nombre el programa: los lee esta sesión, que no tiene los permisos de Brida, y manda la imagen.
    let mut copia = Tee {
        imageless: Some(Vec::new()),
        ..Tee::default()
    };
    loop {
        term.pump_tee(&mut copia);
        if !term.backlogged() {
            break;
        }
    }
    // Títulos, avisos y portapapeles los atiende el panel, que lee la misma salida.
    drop(term.events());
    let pantalla = term.screen_mut();
    let adjuntos = pantalla.take_relayed_blobs().into_iter().map(Aviso::Adjunto);
    let imagenes = pantalla.take_relayed_images().into_iter().map(Aviso::Imagen);
    // Delante de la salida que se refiere a ellos.
    let mut avisos: Vec<_> = adjuntos.chain(imagenes).collect();
    avisos.extend(copia.imageless.filter(|s| !s.is_empty()).map(Aviso::Salida));
    for aviso in avisos {
        let mensaje = en_bytes(&aviso);
        for panel in paneles.iter_mut().filter(|p| p.al_dia) {
            // Lo que no cabe en un mensaje también le falta: se pone al día con la pantalla.
            if panel.debe() > ATRASO || mensaje.is_empty() {
                panel.al_dia = false;
            } else {
                panel.mandar(&mensaje);
            }
        }
    }
    for panel in paneles
        .iter_mut()
        .filter(|p| p.mira && !p.al_dia && p.debe() == 0)
    {
        let entera = |pantalla| en_bytes(&Aviso::Instantanea { nativo, pantalla });
        // Con sus imágenes, salvo que haya una a medio llegar, que quizá no termine nunca, o que juntas no quepan en un mensaje.
        let con_imagenes = term.screen().can_save_live().then(|| entera(term.screen().save_live()));
        let mensaje = con_imagenes.filter(|m| !m.is_empty()).unwrap_or_else(|| entera(term.screen().save()));
        panel.mandar(&mensaje);
        panel.mandar(&en_bytes(&Aviso::Secreto(secreto)));
        panel.al_dia = true;
    }
}

/// Si quien lee del terminal espera líneas enteras: un `cat`, un intérprete a medias. OMP lee tecla a tecla.
fn lee_por_lineas(term: &Terminal) -> bool {
    let Some(fd) = term.pty_fd() else {
        return false;
    };
    let mut modo = std::mem::MaybeUninit::<libc::termios>::uninit();
    // SAFETY: el descriptor es el del pseudoterminal abierto y `tcgetattr` rellena la estructura cuando devuelve cero.
    unsafe {
        libc::tcgetattr(fd, modo.as_mut_ptr()) == 0
            && modo.assume_init().c_lflag & libc::ICANON != 0
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn sin_su_brida_acaba_pero_no_durante_una_actualizacion() {
        let base =
            std::env::temp_dir().join(format!("brida-terminal-sitio-{}", std::process::id()));
        let app = base.join("Brida.app");
        let ayudante = app.join("Contents/Helpers/brida-terminal-sesion");
        std::fs::create_dir_all(&app).expect("se crea");
        std::fs::write(base.join("s.sock"), "").expect("se escribe");
        let mut sitio = Sitio::nuevo(base.join("s.sock"), "/".into(), Some(&ayudante));
        let ahora = Instant::now();
        assert!(!sitio.perdido(ahora));
        std::fs::rename(&app, base.join("aparte")).expect("se aparta");
        assert!(!sitio.perdido(ahora), "puede estar actualizándose");
        std::fs::rename(base.join("aparte"), &app).expect("vuelve");
        assert!(
            !sitio.perdido(ahora + SIN_BRIDA),
            "ha vuelto: la cuenta empieza de cero"
        );
        std::fs::remove_dir_all(&app).expect("a la papelera");
        assert!(!sitio.perdido(ahora + SIN_BRIDA));
        assert!(sitio.perdido(ahora + SIN_BRIDA * 2));
        let mut suelta = Sitio::nuevo(base.join("s.sock"), "/".into(), Some(&base.join("a/b/c/d")));
        assert!(
            !suelta.perdido(ahora + SIN_BRIDA * 9),
            "no va dentro de una app"
        );
        std::fs::remove_dir_all(&base).expect("se borra");
    }
}
