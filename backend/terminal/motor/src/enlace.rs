//! La conexión con el proceso de la sesión, vista por el terminal espejo del panel.

use std::{
    cell::Cell,
    io::{self, BufReader},
    net::Shutdown,
    os::unix::net::UnixStream,
    path::Path,
    sync::{
        Arc, Condvar, Mutex, MutexGuard, PoisonError,
        atomic::{AtomicBool, AtomicI64, Ordering},
        mpsc::{self, Receiver, Sender},
    },
    thread,
};

use brida_terminal_protocolo::{
    Aviso, Medida, Motivo, Peticion, colores::Colores, conectar, presentarse,
};
use stencil_term::{Inbox, Link};
use stencil_thread::Wake;

/// La salida que puede esperar a que el panel la lea. Con el hilo principal parado no se recoge más del socket: la sesión la guarda y,
/// si es mucha, manda la pantalla entera al ponerse al día.
const POR_LEER: usize = 4 << 20;
/// Aún no ha terminado.
const EN_MARCHA: i64 = i64::MIN;

/// Lo que comparten el hilo que lee del socket y el panel.
#[derive(Default)]
struct Estado {
    secreto: AtomicBool,
    fin: AtomicI64,
    cortado: AtomicBool,
    /// Por qué ha dejado de atender la sesión, si lo ha dicho.
    adios: Mutex<Option<Motivo>>,
    pendiente: Pendiente,
}

/// Cuánta salida espera en el buzón del panel.
#[derive(Default)]
struct Pendiente {
    cuenta: Mutex<usize>,
    leido: Condvar,
}

impl Pendiente {
    fn cuenta(&self) -> MutexGuard<'_, usize> {
        // Un número no queda a medias aunque otro hilo falle.
        self.cuenta.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Apunta `mas` y, si ya hay demasiado, espera a que el panel lea.
    fn sumar(&self, mas: usize) {
        let cuenta = self
            .leido
            .wait_while(self.cuenta(), |c| *c > POR_LEER && *c != usize::MAX);
        let mut cuenta = cuenta.unwrap_or_else(PoisonError::into_inner);
        *cuenta = cuenta.saturating_add(mas);
    }

    fn restar(&self, menos: usize) {
        let mut cuenta = self.cuenta();
        if *cuenta != usize::MAX {
            *cuenta = cuenta.saturating_sub(menos);
        }
        self.leido.notify_all();
    }

    /// El panel se va: nadie leerá más.
    fn soltar(&self) {
        *self.cuenta() = usize::MAX;
        self.leido.notify_all();
    }
}

impl Estado {
    fn despedirse(&self, motivo: Motivo) {
        *self.adios.lock().unwrap_or_else(PoisonError::into_inner) = Some(motivo);
    }
}

/// Reparte lo que manda la sesión hasta que se corta.
fn leer(entrada: &mut UnixStream, estado: &Arc<Estado>, fotos: &Sender<Foto>, despertar: &Wake) {
    let mut entrada = BufReader::with_capacity(256 << 10, entrada);
    let mut buzon = Inbox::new();
    while let Ok(aviso) = Aviso::recibir(&mut entrada) {
        match aviso {
            Aviso::Instantanea { nativo, pantalla } => {
                let cuenta = Arc::clone(estado);
                *cuenta.pendiente.cuenta() = 0;
                buzon = Inbox::with_on_consumed(move |leido, _| {
                    let leido = usize::try_from(leido).unwrap_or(usize::MAX);
                    cuenta.pendiente.restar(leido);
                });
                drop(fotos.send(Foto {
                    nativo,
                    pantalla,
                    buzon: buzon.clone(),
                }));
            }
            Aviso::Salida(bytes) => {
                let largo = bytes.len();
                estado.pendiente.sumar(largo);
                buzon.push_output(bytes.into(), largo as u64);
            }
            // El buzón solo avisa de que se ha leído salida: detrás de cada imagen va una vacía que la cuenta.
            Aviso::Imagen(imagen) => {
                let largo = imagen.pixels.len();
                estado.pendiente.sumar(largo);
                buzon.push_image(imagen);
                buzon.push_output(Vec::new().into(), largo as u64);
            }
            Aviso::Adjunto(adjunto) => {
                let largo = adjunto.bytes.len();
                estado.pendiente.sumar(largo);
                buzon.push_blob(adjunto);
                buzon.push_output(Vec::new().into(), largo as u64);
            }
            Aviso::Secreto(si) => estado.secreto.store(si, Ordering::Relaxed),
            Aviso::Adios(motivo) => estado.despedirse(motivo),
            Aviso::Fin(codigo) => estado.fin.store(i64::from(codigo), Ordering::Relaxed),
            // El reto ya se ha contestado, y el informe solo lo recibe quien lo pregunta.
            Aviso::Reto(_) | Aviso::Informe(_) => {}
        }
        despertar.wake();
    }
}

/// Lo que manda la sesión al conectar, y otra vez si el panel se retrasa demasiado.
pub(crate) struct Foto {
    /// El programa puede dibujar su interfaz nativa.
    pub(crate) nativo: bool,
    pub(crate) pantalla: Vec<u8>,
    /// Por dónde llega lo que venga después. Lo que quedara en el anterior ya está en esta pantalla.
    pub(crate) buzon: Inbox,
}

/// Una sesión abierta desde el panel.
pub(crate) struct Sesion {
    peticiones: Sender<Peticion>,
    foto: Receiver<Foto>,
    estado: Arc<Estado>,
    conexion: UnixStream,
    /// Se le ha pedido que termine.
    terminada: Cell<bool>,
}

impl Sesion {
    /// Se conecta y pide la pantalla. Cada cosa que llega despierta al panel.
    pub(crate) fn abrir(
        socket: &Path,
        medida: Medida,
        oscuro: bool,
        colores: Colores,
        despertar: Wake,
    ) -> io::Result<Self> {
        let conexion = conectar(socket)?;
        let estado = Arc::new(Estado {
            fin: AtomicI64::new(EN_MARCHA),
            ..Estado::default()
        });
        let (peticiones, por_enviar) = mpsc::channel::<Peticion>();
        let (con_foto, foto) = mpsc::channel();
        let (mut entrada, mut salida) = (conexion.try_clone()?, conexion.try_clone()?);
        let compartido = Arc::clone(&estado);
        thread::spawn(move || {
            // Fuera del hilo principal: la sesión comprueba antes la firma de Brida.
            match presentarse(&mut entrada) {
                Ok(()) => {
                    // Lo que se haya pedido mientras tanto espera en la cola.
                    let saludo = [
                        Peticion::Saludo { medida, oscuro },
                        Peticion::Colores(Box::new(colores)),
                    ];
                    let peticiones = saludo.into_iter().chain(por_enviar);
                    thread::spawn(move || {
                        for peticion in peticiones {
                            if peticion.enviar(&mut salida).is_err() {
                                break;
                            }
                        }
                    });
                    leer(&mut entrada, &compartido, &con_foto, &despertar);
                }
                Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
                    compartido.despedirse(Motivo::Ajeno);
                }
                Err(_) => {}
            }
            compartido.cortado.store(true, Ordering::Relaxed);
            despertar.wake();
        });
        Ok(Self {
            peticiones,
            foto,
            estado,
            conexion,
            terminada: Cell::new(false),
        })
    }

    /// La última pantalla entera que ha llegado y no se ha enseñado.
    pub(crate) fn foto(&self) -> Option<Foto> {
        self.foto.try_iter().last()
    }

    /// El extremo que escribe del terminal espejo.
    pub(crate) fn enlace(&self) -> Enlace {
        Enlace {
            peticiones: self.peticiones.clone(),
            estado: Arc::clone(&self.estado),
        }
    }

    /// Los colores con los que la sesión contesta al programa.
    pub(crate) fn colores(&self, colores: Colores) {
        drop(self.peticiones.send(Peticion::Colores(Box::new(colores))));
    }

    /// Pide a la sesión que termine su programa. Sale aunque el panel se suelte enseguida: la que está parada lo leerá al volver.
    pub(crate) fn terminar(&self) {
        self.terminada.set(true);
        drop(self.peticiones.send(Peticion::Terminar));
    }

    /// El código con el que acabó el programa.
    pub(crate) fn fin(&self) -> Option<i32> {
        fin(&self.estado)
    }

    /// La conexión se perdió sin que el programa terminara, y el motivo si la sesión lo dijo, como lo lee la app.
    pub(crate) fn cortada(&self) -> Option<&'static str> {
        if !self.estado.cortado.load(Ordering::Relaxed) || self.fin().is_some() {
            return None;
        }
        let adios = *self
            .estado
            .adios
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        Some(match adios {
            Some(Motivo::OtraVersion) => "otra-version",
            Some(Motivo::Ajeno) => "ajena",
            Some(Motivo::AbiertaEnOtro) => "abierta-en-otro",
            None => "",
        })
    }

    /// El programa lee una contraseña. Si ha acabado o no hay conexión, ya no: la entrada segura no puede quedarse puesta.
    pub(crate) fn secreto(&self) -> bool {
        self.estado.secreto.load(Ordering::Relaxed)
            && !self.estado.cortado.load(Ordering::Relaxed)
            && self.fin().is_none()
    }
}

impl Drop for Sesion {
    fn drop(&mut self) {
        let lados = if self.terminada.get() {
            Shutdown::Read
        } else {
            Shutdown::Both
        };
        drop(self.conexion.shutdown(lados));
        self.estado.pendiente.soltar();
    }
}

fn fin(estado: &Estado) -> Option<i32> {
    i32::try_from(estado.fin.load(Ordering::Relaxed)).ok()
}

/// Lo que el terminal espejo manda al programa.
pub(crate) struct Enlace {
    peticiones: Sender<Peticion>,
    estado: Arc<Estado>,
}

impl Enlace {
    fn pedir(&self, peticion: Peticion) {
        // Con la conexión cortada no hay a quién: el panel ya lo enseña.
        drop(self.peticiones.send(peticion));
    }
}

impl Link for Enlace {
    fn write(&mut self, bytes: &[u8]) {
        self.pedir(Peticion::Escribir(bytes.to_vec()));
    }

    fn resize(&mut self, columnas: u16, filas: u16, ancho: u16, alto: u16) {
        let celda = |total: u16, partes: u16| total.checked_div(partes).unwrap_or(0).max(1);
        self.pedir(Peticion::Medir(Medida {
            columnas,
            filas,
            celda_ancho: celda(ancho, columnas),
            celda_alto: celda(alto, filas),
        }));
    }

    fn paste(&mut self, texto: &str, otros: Vec<(String, Vec<u8>)>) {
        self.pedir(Peticion::Pegar(texto.to_owned(), otros));
    }

    fn exit_status(&mut self) -> Option<i32> {
        fin(&self.estado)
    }

    fn clear(&mut self) {
        self.pedir(Peticion::Limpiar);
    }

    fn password_input(&self) -> bool {
        self.estado.secreto.load(Ordering::Relaxed)
    }
}

#[cfg(test)]
mod pruebas {
    use std::time::Duration;

    use stencil_term::{Config, RelayedImage, Screen, Terminal};

    use super::*;

    struct Mudo;

    impl Link for Mudo {
        fn write(&mut self, _: &[u8]) {}
        fn resize(&mut self, _: u16, _: u16, _: u16, _: u16) {}
        fn paste(&mut self, _: &str, _: Vec<(String, Vec<u8>)>) {}
        fn exit_status(&mut self) -> Option<i32> {
            None
        }
        fn clear(&mut self) {}
    }

    /// Una sesión que tarda en leer se encuentra la petición aunque el panel ya no esté.
    #[test]
    fn lo_ultimo_que_se_pide_es_terminar() {
        let ruta = std::env::temp_dir().join(format!("brida-enlace-{}.sock", std::process::id()));
        let escucha = std::os::unix::net::UnixListener::bind(&ruta).expect("se escucha");
        let medida = Medida {
            columnas: 80,
            filas: 24,
            celda_ancho: 8,
            celda_alto: 17,
        };
        let colores = Colores::leer(&(0..60).collect::<Vec<u8>>()).expect("son los justos");
        let panel = Sesion::abrir(&ruta, medida, false, colores, Wake::new(|| {})).expect("conecta");
        let (mut sesion, _) = escucha.accept().expect("llega");
        Aviso::Reto([7; 16]).enviar(&mut sesion).expect("se manda");
        assert!(matches!(Peticion::recibir(&mut sesion), Ok(Peticion::Respuesta(_))));
        for _ in 0..2_000 {
            drop(panel.peticiones.send(Peticion::Escribir(vec![b'a'; 1 << 10])));
        }
        panel.terminar();
        drop(panel);
        thread::sleep(Duration::from_millis(200));
        let mut ultima = None;
        while let Ok(peticion) = Peticion::recibir(&mut sesion) {
            ultima = Some(peticion);
        }
        std::fs::remove_file(&ruta).expect("se borra");
        assert!(matches!(ultima, Some(Peticion::Terminar)));
    }

    /// Con el hilo principal parado, un programa que manda imágenes sin parar no llena la memoria de Brida, y al volver llegan todas.
    #[test]
    fn las_imagenes_tambien_esperan_a_que_el_panel_lea() {
        const IMAGENES: usize = 12;
        let (mut sesion, mut panel) = UnixStream::pair().expect("hay sockets");
        let (estado, (manda, fotos)) = (Arc::new(Estado::default()), mpsc::channel());
        let suyo = Arc::clone(&estado);
        let lee = thread::spawn(move || leer(&mut panel, &suyo, &manda, &Wake::new(|| {})));
        let escribe = thread::spawn(move || {
            let pantalla = Screen::with_config(80, 24, Config::default()).save();
            Aviso::Instantanea { nativo: false, pantalla }.enviar(&mut sesion).expect("se manda");
            for serial in 0..IMAGENES as u64 {
                let imagen = RelayedImage {
                    serial,
                    command: Vec::new(),
                    width: 1024,
                    height: 1024,
                    opaque: false,
                    pixels: vec![0; 4 << 20].into(),
                };
                Aviso::Imagen(imagen).enviar(&mut sesion).expect("se manda");
            }
        });
        let foto = fotos.recv().expect("llega la pantalla");
        thread::sleep(Duration::from_millis(500));
        assert!(!escribe.is_finished(), "lo ha recogido todo sin que nadie lo lea");
        assert!(*estado.pendiente.cuenta() <= POR_LEER + (4 << 20));

        let mut term = Terminal::remote(Screen::with_config(80, 24, Config::default()), Mudo, &foto.buzon);
        while !lee.is_finished() || *estado.pendiente.cuenta() > 0 {
            term.pump();
            thread::sleep(Duration::from_millis(1));
        }
        escribe.join().expect("lo manda todo");
    }
}
