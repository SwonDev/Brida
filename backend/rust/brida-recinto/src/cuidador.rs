//! El cuidador de una tarea: abre su programa encerrado, vive lo que él y no se va hasta que no queda nadie dentro.

use std::fs;
use std::io;
use std::os::fd::AsRawFd as _;
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _};
use std::os::unix::process::CommandExt as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use brida_agentes::encerrados;
use brida_nucleo::util::es_ejecutable;
use brida_nucleo::{Entorno, Error};

use crate::canal::Puerta;
use crate::cuenta::{Cuenta, Dentro, Vigia};
use crate::herramientas::{self, Preparacion};
use crate::paso::{self, Paso};
use crate::perfil::{self, Recinto, Servidores};
use crate::permisos::Permisos;
use crate::puertos::{self, Puertos};
use crate::secreto::Secreto;
use crate::{lanzar, ocupados, reposo, textos};

/// Las variables del terminal y del idioma de la persona que recibe el programa. Ninguna otra: ahí suele haber claves.
const HEREDADAS: [&str; 12] = [
    "TERM",
    "TERM_PROGRAM",
    "TERM_PROGRAM_VERSION",
    "COLORTERM",
    "KITTY_WINDOW_ID",
    "KITTY_PID",
    "COLUMNS",
    "LINES",
    "LANG",
    "TZ",
    "USER",
    "LOGNAME",
];
/// Lo que se deja a la tarea para cerrar cuando se cierra su terminal o se para al cuidador.
const CORTESIA: Duration = Duration::from_secs(5);
/// El código de un programa que se cierra porque se le ha acabado el tiempo, como el de `timeout`.
pub const FUERA_DE_PLAZO: u8 = 124;
/// Lo que lleva sin cambiar una copia cuando se guarda.
pub(crate) const REPOSO: Duration = Duration::from_secs(30);

/// Vuelve a poner en marcha el gestor de modelos y dice su puerto; nada si no se puede.
#[derive(Clone)]
pub struct Reponer(pub Arc<dyn Fn() -> Option<u16> + Send + Sync>);

impl std::fmt::Debug for Reponer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Reponer")
    }
}

/// Una tarea por abrir.
#[derive(Debug)]
pub struct Tarea {
    /// La copia del proyecto.
    pub arbol: PathBuf,
    /// Su carpeta personal.
    pub casa: PathBuf,
    /// Dónde se le dejan las herramientas. Es de Brida: ella solo la lee.
    pub herramientas: PathBuf,
    /// Dónde se cuenta cómo va: junto al registro de la copia.
    pub pulso: PathBuf,
    /// Lo que se hace dentro antes de abrir el programa.
    pub preparacion: Option<Preparacion>,
    /// A qué sitios de internet puede salir.
    pub permisos: Permisos,
    /// Dónde se reparten los puertos entre las tareas.
    pub turnos: PathBuf,
    /// El puerto del gestor de modelos.
    pub gestor: u16,
    /// Lo que se hace si deja de contestar.
    pub reponer: Option<Reponer>,
    /// El socket con el que ese gestor sabe que alguien usa su modelo, si lo tiene.
    pub sesion: Option<PathBuf>,
    /// Puede abrir cualquier puerto, no solo los suyos.
    pub puerto_cualquiera: bool,
    /// Servidores de este Mac que la persona le deja usar.
    pub servidores: Vec<u16>,
    /// Puertos de Brida que no alcanza aunque ahora no escuche nadie: los de los gestores y sus motores.
    pub vedados: Vec<u16>,
    /// La orden que acaba de cerrarla si a este proceso lo matan antes de poder hacerlo.
    pub relevo: Option<(PathBuf, Vec<String>)>,
    /// Lo que se le deja durar. Pasado, se cierra y su código es [`FUERA_DE_PLAZO`].
    pub plazo: Option<Duration>,
    /// Variables que se añaden a las suyas.
    pub variables: Vec<(String, String)>,
    /// El programa y sus argumentos.
    pub orden: Vec<String>,
}

/// Por qué no se ha podido abrir una tarea.
#[non_exhaustive]
#[derive(Debug)]
pub enum Fallo {
    /// El programa no existe o no se puede ejecutar.
    SinPrograma(String),
    /// Falló el sistema.
    Sistema(Error),
}

impl From<Error> for Fallo {
    fn from(causa: Error) -> Self {
        Self::Sistema(causa)
    }
}

impl std::fmt::Display for Fallo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::SinPrograma(programa) => write!(f, "program not found: {programa}"),
            Self::Sistema(causa) => write!(f, "{causa}"),
        }
    }
}

impl std::error::Error for Fallo {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::SinPrograma(_) => None,
            Self::Sistema(causa) => Some(causa),
        }
    }
}

/// Abre la tarea y devuelve el código con el que acaba su programa, cuando ya no queda nada suyo en marcha. Mientras vive,
/// llama a `al_reposar` desde otro hilo cada vez que la copia cambia y luego pasa un rato quieta, y una última vez al acabar.
///
/// # Errors
///
/// [`Fallo`] si no se ha llegado a abrir el programa.
pub fn ejecutar(
    tarea: &Tarea,
    entorno: &Entorno,
    al_reposar: impl Fn() + Send + Sync + 'static,
) -> Result<u8, Fallo> {
    let arbol = suya(&tarea.arbol)?;
    let casa = suya(&tarea.casa)?;
    let persona = real(Path::new(entorno.home_canonico()))?;
    // De un cuidador que murió puede quedar su programa: antes de abrir otro, se cierra.
    encerrados::cerrar(&arbol, &casa);
    tarea.permisos.retomar()?;

    let temporal = Temporal::nuevo(&arbol)?;
    let turno = puertos::tomar(&tarea.turnos)?;
    let path = entorno.var("PATH").unwrap_or("");
    let rustup = entorno
        .var_no_vacia("RUSTUP_HOME")
        .map_or_else(|| persona.join(".rustup"), PathBuf::from);
    let halladas = herramientas::buscar(path, &persona, &rustup);
    halladas
        .preparar(&tarea.herramientas, &casa, textos::idioma_de(entorno))
        .map_err(|causa| Error::io("preparar la carpeta de la tarea", causa))?;
    let (programa, argumentos) = tarea
        .orden
        .split_first()
        .ok_or_else(|| Fallo::SinPrograma(String::new()))?;
    let suyas = real(&tarea.herramientas)?;
    let camino = format!(
        "{}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        herramientas::bin(&suyas).display()
    );
    let programa = localizar(programa, &arbol, &[&camino, path])
        .ok_or_else(|| Fallo::SinPrograma(programa.clone()))?;

    let mut lectura = halladas.lectura;
    lectura.push(suyas.clone());
    // Solo se abre la carpeta de un programa al que no se llega por donde escribe el agente: un enlace suyo abriría a su
    // lectura la carpeta que él quisiera. El programa puede estar en otro disco, que también está cerrado.
    if !pasa_por(&programa, &[&arbol, &casa])
        && let Ok(donde) = programa.canonicalize()
        && perfil::cerrada(&donde, &persona)
    {
        lectura.push(herramientas::raiz(&donde, &persona));
    }
    let recinto = Recinto {
        temporal: temporal.0.clone(),
        lectura,
        ocultos: ["config.toml", "config"]
            .iter()
            .filter_map(|nombre| persona.join(".cargo").join(nombre).canonicalize().ok())
            .collect(),
        terminal: terminal(),
        puertos: turno.puertos,
        servidores_permitidos: tarea.servidores.clone(),
        servidores: servidores(tarea)?,
        arbol,
        casa,
    };
    let secreto =
        Secreto::nuevo().map_err(|causa| Error::io("hacer la clave de la tarea", causa))?;
    let variables = variables(
        tarea,
        &recinto,
        (turno.puertos, &secreto),
        &camino,
        &rustup,
        entorno,
    );
    let mut orden = perfil::orden(&recinto, &persona);
    if let Some(preparacion) = &tarea.preparacion {
        let abrir = preparacion
            .poner(&suyas)
            .map_err(|causa| Error::io("preparar el programa", causa))?;
        orden.push(abrir.to_string_lossy().into_owned());
    }
    orden.push(programa.to_string_lossy().into_owned());
    orden.extend_from_slice(argumentos);

    let (su_arbol, su_casa) = (recinto.arbol.clone(), recinto.casa.clone());
    vigilar_senales(tarea.relevo.clone(), move |senal| {
        // El programa recibe la misma señal; si no hace caso, `cerrar` acaba con él.
        encerrados::avisar(&su_arbol, &su_casa, senal);
        thread::sleep(CORTESIA);
        encerrados::cerrar(&su_arbol, &su_casa);
    })?;
    let cuenta = Arc::default();
    let vigia = Vigia::nuevo(
        tarea.pulso.clone(),
        Dentro::Recinto(recinto.arbol.clone(), recinto.casa.clone()),
        tarea.sesion.clone(),
        Arc::clone(&cuenta),
    );
    let idioma = textos::idioma_de(entorno);
    let paso = paso_de(tarea, secreto, &suyas, &cuenta, idioma);
    paso::abrir(turno.oyente, paso);
    let vigilancia = reposo::vigilar(&recinto.arbol, REPOSO, Arc::new(al_reposar))
        .map_err(|causa| Error::io("vigilar los cambios de la copia", causa))?;
    let antes = Pantalla::guardar(recinto.terminal.as_deref());
    let pid = lanzar::lanzar(&orden, &variables, &recinto.arbol)
        .map_err(|causa| Error::io("abrir el programa", causa))?;
    vigia.escribir();
    vigia.mirar();
    let vencido = poner_plazo(&recinto, tarea.plazo);
    let codigo = lanzar::esperar(pid).map_err(|causa| Error::io("esperar al programa", causa));
    encerrados::cerrar(&recinto.arbol, &recinto.casa);
    drop(antes);
    drop(vigilancia);
    let fuera = vencido.load(Ordering::Acquire).then_some(FUERA_DE_PLAZO);
    let codigo = fuera.map_or(codigo, Ok)?;
    Vigia::acabar(&tarea.pulso, Some(&cuenta), codigo);
    Ok(codigo)
}

/// Por dónde habla la tarea con su modelo, con Brida y con internet.
fn paso_de(
    tarea: &Tarea,
    secreto: Secreto,
    herramientas: &Path,
    cuenta: &Arc<Cuenta>,
    idioma: &'static str,
) -> Paso {
    Paso {
        secreto,
        permisos: tarea.permisos.clone(),
        gestor: tarea.gestor,
        reponer: tarea.reponer.clone(),
        idioma,
        salida: paso::salir,
        motivos: herramientas::motivos(herramientas),
        cuenta: Arc::clone(cuenta),
        puerta: Arc::new(Puerta::nueva(tarea.pulso.clone(), idioma)),
    }
}

/// Pasado `plazo`, cierra lo que haya dentro. Lo que devuelve dice si ha llegado a hacerlo.
fn poner_plazo(recinto: &Recinto, plazo: Option<Duration>) -> Arc<AtomicBool> {
    let vencido = Arc::new(AtomicBool::new(false));
    if let Some(plazo) = plazo {
        let (arbol, casa) = (recinto.arbol.clone(), recinto.casa.clone());
        let vencido = Arc::clone(&vencido);
        thread::spawn(move || {
            thread::sleep(plazo);
            vencido.store(true, Ordering::Release);
            encerrados::cerrar(&arbol, &casa);
        });
    }
    vencido
}

/// Con cualquier puerto, no llega a los que ya están ocupados ni a los de Brida.
fn servidores(tarea: &Tarea) -> Result<Servidores, Error> {
    if !tarea.puerto_cualquiera {
        return Ok(Servidores::Propios);
    }
    let ocupados =
        ocupados::que_escuchan().map_err(|causa| Error::io("ver los puertos ocupados", causa))?;
    Ok(Servidores::Cualquiera {
        vetados: ocupados
            .into_iter()
            .chain(puertos::de_brida())
            .chain(tarea.vedados.iter().copied())
            .collect(),
    })
}

/// El entorno del programa, entero: lo que no está aquí no lo ve.
fn variables(
    tarea: &Tarea,
    recinto: &Recinto,
    (puertos, secreto): (Puertos, &Secreto),
    camino: &str,
    rustup: &Path,
    entorno: &Entorno,
) -> Vec<(String, String)> {
    let casa = recinto.casa.display().to_string();
    let paso = secreto.proxy(puertos.paso());
    let locales = "localhost,127.0.0.1,::1";
    let mut salida: Vec<(String, String)> = [
        ("HOME", casa.clone()),
        // Los programas de Apple preguntan por la carpeta de la persona a macOS, y no a `HOME`.
        ("CFFIXED_USER_HOME", casa),
        ("TMPDIR", format!("{}/", recinto.temporal.display())),
        // Sin ella, pnpm pone sus cerrojos en una carpeta de `/private/tmp` que comparte con el pnpm de la persona.
        ("XDG_RUNTIME_DIR", recinto.temporal.display().to_string()),
        ("PATH", camino.to_owned()),
        ("SHELL", "/bin/zsh".to_owned()),
        ("PORT", puertos.primero().to_string()),
        (
            "BRIDA_MODELO",
            format!("{}/v1", secreto.direccion(puertos.paso())),
        ),
        ("HTTP_PROXY", paso.clone()),
        ("HTTPS_PROXY", paso.clone()),
        ("ALL_PROXY", paso.clone()),
        ("NO_PROXY", locales.to_owned()),
        ("http_proxy", paso.clone()),
        ("https_proxy", paso.clone()),
        ("all_proxy", paso),
        ("no_proxy", locales.to_owned()),
        // Quien pide a macOS que valide un certificado habla con `trustd`, que descarga por su cuenta lo que diga el
        // certificado: sería salir a internet sin permiso. Con esto validan ellos, con las autoridades de macOS.
        ("SSL_CERT_FILE", "/etc/ssl/cert.pem".to_owned()),
        // Lo que deja Python al pasar unas pruebas acabaría en los cambios de la tarea si el proyecto no lo ignora.
        ("PYTHONDONTWRITEBYTECODE", "1".to_owned()),
        // `gh` manda lo que se usa a GitHub y busca versiones nuevas: serían preguntas de internet que nadie ha pedido.
        ("GH_TELEMETRY", "0".to_owned()),
        ("GH_NO_UPDATE_NOTIFIER", "1".to_owned()),
        ("DO_NOT_TRACK", "1".to_owned()),
        // `fetch` de Node no mira el proxy si no se le dice.
        ("NODE_USE_ENV_PROXY", "1".to_owned()),
    ]
    .into_iter()
    .map(|(nombre, valor)| (nombre.to_owned(), valor))
    .collect();
    // Ante una negativa, npm y pnpm vuelven a probar a los 10 y a los 60 segundos, y parecen colgados.
    for gestor in ["npm", "pnpm"] {
        for (ajuste, ms) in [("mintimeout", "500"), ("maxtimeout", "2000")] {
            salida.push((
                format!("{gestor}_config_fetch_retry_{ajuste}"),
                ms.to_owned(),
            ));
        }
    }
    if rustup.is_dir() {
        salida.push(("RUSTUP_HOME".to_owned(), rustup.display().to_string()));
    }
    salida.extend(
        entorno
            .variables()
            .iter()
            .filter(|(nombre, _)| HEREDADAS.contains(&nombre.as_str()) || nombre.starts_with("LC_"))
            .map(|(nombre, valor)| (nombre.clone(), valor.clone())),
    );
    for (nombre, valor) in &tarea.variables {
        salida.retain(|(n, _)| n != nombre);
        salida.push((nombre.clone(), valor.clone()));
    }
    salida
}

/// Dónde está el programa: el nombre se busca en los `caminos`, por orden, y una ruta parte de la copia.
fn localizar(programa: &str, arbol: &Path, caminos: &[&str]) -> Option<PathBuf> {
    if programa.contains('/') {
        return Some(arbol.join(programa)).filter(|ruta| es_ejecutable(ruta));
    }
    caminos
        .iter()
        .flat_map(|camino| camino.split(':'))
        .filter(|carpeta| carpeta.starts_with('/'))
        .map(|carpeta| Path::new(carpeta).join(programa))
        .find(|ruta| es_ejecutable(ruta))
}

/// ¿Se llega a `ruta`, siguiendo sus enlaces de uno en uno, por alguna de esas `carpetas`? Se comparan las carpetas y no sus
/// nombres: el disco no suele distinguir mayúsculas, y macOS da más de un camino a la misma.
fn pasa_por(ruta: &Path, carpetas: &[&Path]) -> bool {
    /// Los que sigue macOS antes de darse por vencido.
    const ENLACES: usize = 32;
    let cual = |ruta: &Path| fs::symlink_metadata(ruta).map(|datos| (datos.dev(), datos.ino()));
    let suyas: Vec<_> = carpetas.iter().filter_map(|c| cual(c).ok()).collect();
    let al_reves = |ruta: &Path| -> Vec<PathBuf> {
        let mut tramos: Vec<PathBuf> = ruta.components().map(|t| Path::new(&t).into()).collect();
        tramos.reverse();
        tramos
    };
    let mut quedan = al_reves(ruta);
    let mut actual = PathBuf::from("/");
    let mut seguidos = 0;
    while let Some(tramo) = quedan.pop() {
        if tramo.as_os_str() == ".." {
            actual.pop();
            continue;
        }
        // Un tramo absoluto, `/`, vuelve al principio.
        let aqui = actual.join(tramo);
        if cual(&aqui).is_ok_and(|esta| suyas.contains(&esta)) {
            return true;
        }
        match fs::read_link(&aqui) {
            Ok(_) if seguidos == ENLACES => return true,
            Ok(destino) => {
                seguidos += 1;
                quedan.extend(al_reves(&destino));
            }
            Err(_) => actual = aqui,
        }
    }
    false
}

/// Como [`real`], y además es una carpeta y no un enlace: lo que abre el recinto no lo elige el agente.
fn suya(ruta: &Path) -> Result<PathBuf, Error> {
    if fs::symlink_metadata(ruta).is_ok_and(|datos| datos.is_dir()) {
        return real(ruta);
    }
    Err(Error::io(
        format!("abrir {}", ruta.display()),
        io::Error::from(io::ErrorKind::NotADirectory),
    ))
}

fn real(ruta: &Path) -> Result<PathBuf, Error> {
    ruta.canonicalize()
        .map_err(|causa| Error::io(format!("abrir {}", ruta.display()), causa))
}

/// El terminal en el que corre el cuidador.
pub(crate) fn terminal() -> Option<PathBuf> {
    let mut nombre = [0_u8; 128];
    [0, 1, 2].into_iter().find_map(|descriptor| {
        // SAFETY: `nombre` es un búfer propio y se dice su tamaño; la función lo acaba en nulo si devuelve 0.
        let codigo =
            unsafe { libc::ttyname_r(descriptor, nombre.as_mut_ptr().cast(), nombre.len()) };
        let texto = std::ffi::CStr::from_bytes_until_nul(&nombre).ok()?;
        (codigo == 0).then(|| PathBuf::from(texto.to_string_lossy().into_owned()))
    })
}

/// La carpeta de temporales de la tarea, que se borra al acabar.
#[derive(Debug)]
struct Temporal(PathBuf);

impl Temporal {
    /// Dónde está la de una copia, y de quién tiene que ser.
    fn de(arbol: &Path) -> (PathBuf, libc::uid_t) {
        // SAFETY: no toma argumentos y no falla.
        let persona = unsafe { libc::getuid() };
        let nombre = format!("/private/tmp/brida-{persona}-{:016x}", huella(arbol));
        (PathBuf::from(nombre), persona)
    }

    /// Una por copia y con el nombre corto. `/private/tmp` es de todos: si ya hay algo con ese nombre, se quita, y se crea de
    /// nuevo sin seguir enlaces.
    fn nuevo(arbol: &Path) -> Result<Self, Error> {
        let (ruta, persona) = Self::de(arbol);
        let fallo = |causa| Error::io(format!("preparar {}", ruta.display()), causa);
        match fs::symlink_metadata(&ruta) {
            Ok(datos) if datos.is_dir() && datos.uid() == persona => {
                fs::remove_dir_all(&ruta).map_err(fallo)?;
            }
            Ok(_) => fs::remove_file(&ruta).map_err(fallo)?,
            Err(_) => {}
        }
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&ruta)
            .map_err(fallo)?;
        Ok(Self(ruta))
    }
}

/// Quita los temporales que dejó un cuidador al que mataron. Ya no puede quedar nadie dentro.
pub(crate) fn quitar_temporales(arbol: &Path) {
    let (ruta, persona) = Temporal::de(arbol);
    // `/private/tmp` es de todos: solo una carpeta suya, y no un enlace.
    if fs::symlink_metadata(&ruta).is_ok_and(|d| d.is_dir() && d.uid() == persona) {
        let _ = fs::remove_dir_all(&ruta);
    }
}

impl Drop for Temporal {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// FNV-1a: un nombre estable entre ejecuciones, no una protección.
fn huella(ruta: &Path) -> u64 {
    ruta.as_os_str()
        .as_encoded_bytes()
        .iter()
        .fold(0xcbf2_9ce4_8422_2325, |suma, byte| {
            (suma ^ u64::from(*byte)).wrapping_mul(0x0100_0000_01b3)
        })
}

/// El terminal tal como estaba: un programa que se cierra mal lo deja sin eco. Al soltarlo se repone, y se tira lo que haya
/// quedado sin leer, que si no lo recibiría el terminal de la persona.
pub(crate) struct Pantalla(Option<(fs::File, libc::termios)>);

impl Pantalla {
    pub(crate) fn guardar(terminal: Option<&Path>) -> Self {
        let abierto = terminal.and_then(|ruta| fs::File::open(ruta).ok());
        Self(abierto.and_then(|terminal| {
            // SAFETY: `termios` son enteros: en ceros es válido.
            let mut ajustes: libc::termios = unsafe { std::mem::zeroed() };
            // SAFETY: `ajustes` es propio y el descriptor está abierto.
            let codigo = unsafe { libc::tcgetattr(terminal.as_raw_fd(), &raw mut ajustes) };
            (codigo == 0).then_some((terminal, ajustes))
        }))
    }
}

impl Drop for Pantalla {
    fn drop(&mut self) {
        if let Some((terminal, ajustes)) = &self.0 {
            // SAFETY: los ajustes salieron de `tcgetattr` sobre este mismo terminal, que sigue abierto.
            unsafe { libc::tcsetattr(terminal.as_raw_fd(), libc::TCSAFLUSH, &raw const *ajustes) };
        }
    }
}

/// Abre el relevo fuera de este terminal, para que no se cierre con él. Si no se puede, queda lo que dé tiempo a cerrar aquí.
fn llamar(programa: &Path, argumentos: &[String]) {
    let mut orden = Command::new(programa);
    orden
        .args(argumentos)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let sesion_propia = || {
        // SAFETY: `setsid` no tiene precondiciones. Si falla, el relevo sale igual en la de este terminal.
        unsafe { libc::setsid() };
        Ok(())
    };
    // SAFETY: el cierre solo llama a `setsid`, que es segura entre `fork` y `exec` y no toca memoria de este proceso.
    unsafe { orden.pre_exec(sesion_propia) };
    let _ = orden.spawn();
}

/// Desde aquí ⌃C es para el programa y no para el cuidador, y si se cierra el terminal o se para al cuidador, se cierra lo que
/// haya dentro con `cerrar`, que recibe la señal. El terminal solo espera un segundo antes de matar al cuidador, así que antes se llama a
/// su relevo.
pub(crate) fn vigilar_senales(
    relevo: Option<(PathBuf, Vec<String>)>,
    cerrar: impl FnOnce(libc::c_int) + Send + 'static,
) -> Result<(), Error> {
    for senal in [libc::SIGINT, libc::SIGQUIT, libc::SIGTTOU] {
        // SAFETY: no instala código: solo ignora la señal.
        unsafe { libc::signal(senal, libc::SIG_IGN) };
    }
    // SAFETY: `sigset_t` es un entero: en ceros es válido.
    let mut cierre: libc::sigset_t = unsafe { std::mem::zeroed() };
    // SAFETY: es un conjunto propio y vivo.
    unsafe { libc::sigemptyset(&raw mut cierre) };
    for senal in [libc::SIGHUP, libc::SIGTERM] {
        // Quien lo lanza puede ignorarlas (`nohup`), y una señal ignorada no llega ni a quien la espera.
        // SAFETY: no instala código: la deja como de fábrica.
        unsafe { libc::signal(senal, libc::SIG_DFL) };
        // SAFETY: el conjunto está iniciado.
        unsafe { libc::sigaddset(&raw mut cierre, senal) };
    }
    // Se bloquean antes de crear ningún hilo: los que nazcan después heredan el bloqueo, y solo las recibe el que las espera.
    // SAFETY: el conjunto está iniciado y no se pide el anterior.
    let codigo =
        unsafe { libc::pthread_sigmask(libc::SIG_BLOCK, &raw const cierre, std::ptr::null_mut()) };
    if codigo != 0 {
        return Err(Error::io(
            "preparar las señales",
            io::Error::from_raw_os_error(codigo),
        ));
    }
    thread::spawn(move || {
        let mut senal = 0;
        // SAFETY: el conjunto está iniciado y `senal` es un entero propio.
        if unsafe { libc::sigwait(&raw const cierre, &raw mut senal) } == 0 {
            if let Some((programa, argumentos)) = relevo {
                llamar(&programa, &argumentos);
            }
            cerrar(senal);
        }
    });
    Ok(())
}
