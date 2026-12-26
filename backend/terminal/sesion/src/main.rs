//! Una sesión de terminal: un proceso por programa, que sigue vivo cuando Brida se cierra.
//!
//! ```text
//! brida-terminal-sesion --abrir              abre un programa; la orden, en JSON, llega por la entrada estándar
//! brida-terminal-sesion --vivas CARPETA      las sesiones que contestan, en JSON, de la más antigua a la más nueva
//! brida-terminal-sesion --terminar RUTA      acaba el programa de esa sesión y vuelve cuando ya no está
//! brida-terminal-sesion --matar RUTA         lo mismo sin pedírselo a la sesión, para la que no contesta
//! ```
//!
//! Antes de la orden, el ayudante escribe 16 bytes al azar por ese mismo socket y espera recibirlos de vuelta ([`firma`]).
//!
//! La orden: `{"socket", "carpeta", "historial", "nativo", "programa": ["/ruta", "argumentos"…]}`. El entorno del programa es el que
//! recibe este proceso.
//!
//! `--abrir` lanza otro proceso, que es la sesión, y espera a que escuche. Ese abre el programa en un pseudoterminal con el núcleo de
//! Tern y atiende un socket que solo puede abrir su cuenta y, si Brida va firmada, solo Brida ([`firma`]). Quien se conecta recibe la
//! pantalla entera y, desde ahí, la salida tal cual. Acaba cuando acaba el programa, o cuando ya nadie puede volver a ella
//! ([`vida`]). Si la sesión ya existe, sale con el código 3 sin tocarla.

mod carpeta;
mod firma;
mod procesos;
mod vida;

use std::{
    fs,
    io::{self, Read, Write},
    os::{
        fd::{AsFd, AsRawFd},
        unix::{net::UnixStream, process::CommandExt},
    },
    path::{Path, PathBuf},
    process::{Command, ExitCode, Stdio},
    sync::{Arc, mpsc},
    thread,
};

use brida_terminal_protocolo::{Aviso, PLAZO, Peticion, Reto, colores::Colores, misma_cuenta};
use serde_json::Value;
use stencil_term::{Config, ShellIntegration, SpawnOptions, TermProgram, Terminal};
use stencil_thread::Wake;

use self::{
    carpeta::CarpetaAjena,
    firma::{Guardia, Rol},
    vida::{Sitio, Suceso},
};

/// Los códigos de salida que la app explica con sus palabras y en su idioma (`SesionTerminal.Fallo`).
mod salida {
    /// Hay una sesión con ese nombre: quien la pide puede usarla.
    pub(crate) const YA_ESTA: u8 = 3;
    pub(crate) const CARPETA_AJENA: u8 = 4;
    pub(crate) const CON_PERMISOS_AJENOS: u8 = 5;
    pub(crate) const SIN_FIRMA: u8 = 6;
}
/// Lo que la sesión escribe cuando ya se puede volver a ella.
const LISTA: &str = "lista";
/// La marca del proceso que es la sesión.
const POR_SI_MISMA: &str = "--por-si-misma";

struct Orden {
    socket: PathBuf,
    carpeta: PathBuf,
    historial: usize,
    /// El programa puede dibujar su interfaz nativa (OMP). Para los demás, el protocolo de Tern no existe.
    nativo: bool,
    /// Hay programas que los preguntan nada más nacer, antes de que haya un panel que los diga.
    colores: Colores,
    programa: Vec<String>,
}

impl Orden {
    fn leer(json: &[u8]) -> Option<Self> {
        let datos: Value = serde_json::from_slice(json).ok()?;
        let programa: Vec<String> = datos["programa"]
            .as_array()?
            .iter()
            .map(|a| a.as_str().map(str::to_owned))
            .collect::<Option<_>>()?;
        let orden = Self {
            socket: datos["socket"].as_str()?.into(),
            carpeta: datos["carpeta"].as_str()?.into(),
            historial: usize::try_from(datos["historial"].as_u64()?).ok()?,
            nativo: datos["nativo"].as_bool()?,
            colores: Colores::leer(&serde_json::from_value::<Vec<u8>>(datos["colores"].clone()).ok()?)?,
            programa,
        };
        (orden.socket.is_absolute() && !orden.programa.is_empty()).then_some(orden)
    }

    /// La orden de quien lanza. Firmada, solo de Brida: si no, cualquier programa abriría lo que quisiera con los permisos que macOS
    /// haya dado a las sesiones. Por eso llega por un socket, que dice quién hay al otro lado, y no en los argumentos.
    ///
    /// Nada, si quien lanza no es Brida.
    fn recibir(guardia: &Guardia) -> io::Result<Option<Self>> {
        // Una copia: si se cerrara la original, lo siguiente que se abra ocuparía su número y `soltar_entradas` lo pisaría.
        let mut entrada = UnixStream::from(io::stdin().as_fd().try_clone_to_owned()?);
        entrada.set_read_timeout(Some(PLAZO))?;
        let quien = guardia.recibir(&entrada, |reto| {
            let mut hilo = &entrada;
            hilo.write_all(&reto)?;
            let mut respuesta = Reto::default();
            hilo.read_exact(&mut respuesta).map(|()| respuesta)
        });
        if quien != Some(Rol::App) || !Guardia::es_quien_lanza(&entrada) {
            return Ok(None);
        }
        let mut json = Vec::new();
        entrada.read_to_end(&mut json)?;
        Self::leer(&json)
            .map(Some)
            .ok_or_else(|| io::ErrorKind::InvalidInput.into())
    }
}

fn abrir(orden: &Orden, despertar: Wake) -> Result<Terminal, String> {
    let argumentos: Vec<&str> = orden.programa[1..].iter().map(String::as_str).collect();
    // Quien lanza la sesión decide el entorno entero. El terminal solo añade lo que lo describe a él.
    let base: Vec<(String, String)> = std::env::vars().collect();
    let mut opciones = SpawnOptions::new(&orden.programa[0], &argumentos, &orden.carpeta, 120, 40);
    opciones.shell_integration = ShellIntegration::Disabled;
    opciones.base_env = Some(&base);
    opciones.config = Config {
        scrollback_lines: orden.historial,
        surfaces: orden.nativo,
        theme: orden.colores.tema(),
        // OMP enciende su interfaz nativa al leer el nombre de Tern, sin esperar a preguntar.
        term_program: Some(TermProgram {
            name: if orden.nativo { "tern" } else { "Brida" }.into(),
            version: if orden.nativo {
                env!("TERN_VERSION")
            } else {
                env!("CARGO_PKG_VERSION")
            }
            .into(),
        }),
        blob_cache: orden.socket.parent().map(|c| c.join("imagenes")),
        relay_blobs: true,
        ..Config::default()
    };
    Terminal::spawn_with(opciones, despertar).map_err(|e| e.to_string())
}

/// Lanza la sesión y espera a que se pueda volver a ella.
///
/// macOS atribuye los permisos (micrófono, discos, Accesibilidad) a la app que lanzó un proceso, y sus hijos los heredan. Lo que se
/// ejecute en el terminal no debe usar los de Brida, así que la sesión nace sin esa atribución.
fn lanzar() -> io::Result<ExitCode> {
    let mut orden = Command::new(std::env::current_exe()?);
    orden.arg(POR_SI_MISMA).stdout(Stdio::piped());
    // SAFETY: `setsid` se puede llamar entre `fork` y `exec`.
    unsafe {
        orden.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    stencil_os::responsibility::disclaim(&mut orden)?;
    let mut sesion = orden.spawn()?;
    let mut respuesta = String::new();
    if let Some(mut salida) = sesion.stdout.take() {
        salida.read_to_string(&mut respuesta)?;
    }
    if respuesta == LISTA {
        return Ok(ExitCode::SUCCESS);
    }
    let codigo = sesion.wait()?.code();
    Ok(codigo
        .and_then(|c| u8::try_from(c).ok())
        .filter(|c| *c != 0)
        .map_or(ExitCode::FAILURE, ExitCode::from))
}

/// En un volumen de red no se puede renunciar a los permisos de quien lanza: entonces no se sigue.
fn es_su_responsable() -> bool {
    unsafe extern "C" {
        /// De libSystem, privada: el proceso cuyos permisos usa `pid`.
        fn responsibility_get_pid_responsible_for_pid(pid: libc::pid_t) -> libc::pid_t;
    }
    // SAFETY: es una consulta por número de proceso; no recibe memoria.
    unsafe {
        let yo = libc::getpid();
        responsibility_get_pid_responsible_for_pid(yo) == yo
    }
}

/// Los descriptores estándar son los de quien lanzó: se sueltan para no dejarle una tubería abierta.
fn soltar_entradas() {
    if let Ok(nada) = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open("/dev/null")
    {
        for fd in 0..3 {
            // SAFETY: duplica un descriptor abierto sobre los tres estándar.
            unsafe { libc::dup2(nada.as_raw_fd(), fd) };
        }
    }
}

/// La sesión, de principio a fin.
fn ser_la_sesion() -> io::Result<ExitCode> {
    if !es_su_responsable() {
        return Ok(ExitCode::from(salida::CON_PERMISOS_AJENOS));
    }
    let Ok(guardia) = Guardia::propia() else {
        return Ok(ExitCode::from(salida::SIN_FIRMA));
    };
    let Some(orden) = Orden::recibir(&guardia)? else {
        return Ok(ExitCode::from(salida::SIN_FIRMA));
    };
    let (entrada, sucesos) = mpsc::channel();
    // El nombre es suyo hasta que acabe este proceso.
    let (escucha, _cogido) = match carpeta::escuchar(&orden.socket) {
        Err(e) if e.kind() == io::ErrorKind::AddrInUse => {
            return Ok(ExitCode::from(salida::YA_ESTA));
        }
        otra => otra?,
    };
    let programa = entrada.clone();
    let term = abrir(
        &orden,
        Wake::new(move || {
            let _ = programa.send(Suceso::Programa);
        }),
    )
    .map_err(|e| {
        let _ = carpeta::recoger(&orden.socket);
        io::Error::other(e)
    })?;
    let ayudante = std::env::current_exe().ok();
    let mut sitio = Sitio::nuevo(orden.socket, orden.carpeta, ayudante.as_deref());
    print!("{LISTA}");
    io::stdout().flush()?;
    soltar_entradas();

    let conexiones = entrada.clone();
    let guardia = Arc::new(guardia);
    thread::spawn(move || {
        for conexion in escucha.incoming().flatten().filter(misma_cuenta) {
            // Mirar la firma puede tardar: cada uno, aparte, para que nadie haga esperar a los demás.
            let (conexiones, guardia) = (conexiones.clone(), Arc::clone(&guardia));
            thread::spawn(move || {
                let rol = guardia.recibir(&conexion, |reto| {
                    let mut hilo = &conexion;
                    hilo.set_read_timeout(Some(PLAZO))?;
                    Aviso::Reto(reto).enviar(&mut hilo)?;
                    let respuesta = Peticion::recibir(&mut hilo)?;
                    hilo.set_read_timeout(None)?;
                    match respuesta {
                        Peticion::Respuesta(respuesta) => Ok(respuesta),
                        _ => Err(io::ErrorKind::InvalidData.into()),
                    }
                });
                let _ = conexiones.send(Suceso::Conexion(conexion, rol));
            });
        }
    });
    let codigo = vida::mantener(term, orden.nativo, &mut sitio, &sucesos, &entrada);
    if sitio.es_suyo() == Some(true) {
        let _ = carpeta::recoger(&sitio.socket);
    }
    Ok(ExitCode::from(u8::try_from(codigo).unwrap_or(1)))
}

fn main() -> ExitCode {
    let mut argumentos = std::env::args_os().skip(1);
    let modo = argumentos.next().unwrap_or_default();
    let ruta = argumentos.next().unwrap_or_default();
    let hecho = match modo.to_str() {
        Some("--abrir") => lanzar(),
        Some(POR_SI_MISMA) => ser_la_sesion(),
        Some("--vivas") => carpeta::vivas(Path::new(&ruta)).map(|vivas| {
            println!("{vivas}");
            ExitCode::SUCCESS
        }),
        Some("--terminar") => carpeta::terminar(Path::new(&ruta)).map(|()| ExitCode::SUCCESS),
        Some("--matar") => carpeta::matar(Path::new(&ruta)).map(|()| ExitCode::SUCCESS),
        _ => Err(io::Error::other(
            "uso: brida-terminal-sesion --abrir | --vivas CARPETA | --terminar RUTA | --matar RUTA",
        )),
    };
    hecho.unwrap_or_else(|e| {
        eprintln!("{e}");
        if e.get_ref().is_some_and(|e| e.is::<CarpetaAjena>()) {
            ExitCode::from(salida::CARPETA_AJENA)
        } else {
            ExitCode::FAILURE
        }
    })
}
