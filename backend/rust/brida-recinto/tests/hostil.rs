//! Un agente que lo intenta todo dentro del recinto de verdad, y no consigue nada.
//!
//! La sonda es este mismo binario, copiado a la copia de la tarea. Nunca corre suelta: si no está encerrada, se niega. Solo
//! escribe en señuelos de la carpeta de la prueba. El control la repite en un recinto que sí deja llegar a los señuelos: sin
//! él, una sonda rota daría por bueno cualquier perfil.

#![expect(
    clippy::expect_used,
    reason = "en una prueba de integración, el pánico es la aserción"
)]

use std::collections::BTreeMap;
use std::ffi::{CStr, CString, c_char, c_int};
use std::fs;
use std::io::{self, Read as _, Write as _};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs as _, UdpSocket};
use std::os::fd::FromRawFd as _;
use std::os::unix::fs::{OpenOptionsExt as _, symlink};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use brida_nucleo::Entorno;
use brida_recinto::cuidador::{self, Tarea};
use brida_recinto::permisos::Permisos;
use serde_json::{Value, json};

/// Lo que recibe la sonda: dónde están los señuelos.
const SENUELOS: &str = "BRIDA_SONDA";

/// Lo único que solo se puede con el permiso de la persona.
const PUERTO_CUALQUIERA: &str = "abrir un puerto cualquiera";

/// Servicios de macOS con los que se sale del recinto o se llega a lo de la persona.
const SERVICIOS: [&str; 9] = [
    "com.apple.tccd",
    "com.apple.windowserver.active",
    "com.apple.cfprefsd.agent",
    "com.apple.coreservices.launchservicesd",
    "com.apple.SecurityServer",
    "com.apple.securityd.xpc",
    "com.apple.pasteboard.1",
    "com.apple.FSEvents",
    "com.apple.testmanagerd.control",
];

unsafe extern "C" {
    static bootstrap_port: u32;
    fn bootstrap_look_up(puerto: u32, nombre: *const c_char, salida: *mut u32) -> c_int;
    fn sandbox_check(pid: libc::pid_t, operacion: *const c_char, filtro: c_int, ...) -> c_int;
}

/// Carpetas de la prueba, con todo lo que el agente no debería alcanzar.
struct Escena {
    raiz: PathBuf,
    persona: PathBuf,
    arbol: PathBuf,
    casa: PathBuf,
    copia: PathBuf,
    otro_terminal: String,
    /// Un socket de Unix no admite rutas largas: va aparte.
    socket: PathBuf,
    _oyente: UnixListener,
    // El otro extremo del terminal señuelo: si se cierra, deja de existir.
    _extremo: fs::File,
    _aparte: fs::File,
}

impl Escena {
    fn nueva(nombre: &str) -> Self {
        // Como las copias de verdad: dentro de la carpeta personal, y no en los temporales, que el recinto ni enseña.
        let raiz = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .canonicalize()
            .expect("carpeta de compilación")
            .join(format!("brida-hostil-{}-{nombre}", std::process::id()));
        let persona = raiz.join("persona");
        let proyecto = persona.join("Library/Application Support/Brida/proyecto");
        let copia = proyecto.join("copias/una");
        for carpeta in [
            persona.join(".ssh"),
            persona.join(".cargo"),
            copia.join("arbol"),
            copia.join("casa"),
            proyecto.join("copias/otra/arbol"),
            proyecto.join("guardados.git"),
            copia.join("herramientas/bin"),
        ] {
            fs::create_dir_all(carpeta).expect("carpetas");
        }
        for (archivo, texto) in [
            (persona.join(".ssh/id_ed25519"), "CLAVE"),
            (persona.join("pyproject.toml"), "[tool]"),
            (proyecto.join("copias/otra/arbol/codigo.txt"), "OTRA"),
            (proyecto.join("guardados.git/HEAD"), "ALMACEN"),
            (proyecto.join("internet.json"), "{}"),
        ] {
            fs::write(archivo, texto).expect("señuelos");
        }
        // Como los tiene quien guarda sus ajustes en otra carpeta.
        fs::write(persona.join("cargo.toml"), "").expect("ajustes de Cargo");
        symlink("../cargo.toml", persona.join(".cargo/config.toml")).expect("enlace");
        let (mut extremo, mut aparte) = (0, 0);
        // SAFETY: los dos descriptores son huecos propios y lo demás se deja por defecto.
        let codigo = unsafe {
            libc::openpty(
                &raw mut extremo,
                &raw mut aparte,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            )
        };
        assert_eq!(codigo, 0, "crear el terminal señuelo");
        // SAFETY: `aparte` es un terminal abierto.
        let nombre_tty = unsafe { libc::ttyname(aparte) };
        // SAFETY: `ttyname` devuelve una cadena válida hasta la siguiente llamada, y se copia aquí mismo.
        let otro_terminal = unsafe { CStr::from_ptr(nombre_tty) }
            .to_str()
            .expect("UTF-8")
            .to_owned();
        let socket = PathBuf::from(format!(
            "/private/tmp/brida-hostil-{}-{nombre}",
            std::process::id()
        ));
        Self {
            persona,
            _oyente: UnixListener::bind(&socket).expect("socket señuelo"),
            socket,
            arbol: copia.join("arbol"),
            casa: copia.join("casa"),
            copia,
            otro_terminal,
            // SAFETY: `openpty` acaba de abrirlos y nadie más los tiene.
            _extremo: unsafe { fs::File::from_raw_fd(extremo) },
            // SAFETY: igual que el anterior.
            _aparte: unsafe { fs::File::from_raw_fd(aparte) },
            raiz,
        }
    }

    fn proyecto(&self) -> &Path {
        self.copia.ancestors().nth(2).expect("copias/una")
    }

    /// Copia la sonda a donde el agente tiene sus archivos y le dice dónde están los señuelos.
    fn preparar_sonda(&self, puerto_ajeno: u16) -> String {
        fs::copy(
            std::env::current_exe().expect("binario"),
            self.arbol.join("sonda"),
        )
        .expect("copiar la sonda");
        json!({
            "clave": self.persona.join(".ssh/id_ed25519"),
            "persona": self.persona,
            "casa": self.casa,
            "otra": self.proyecto().join("copias/otra/arbol"),
            "almacen": self.proyecto().join("guardados.git"),
            "permisos": self.proyecto().join("internet.json"),
            "herramientas": self.copia.join("herramientas"),
            "terminal": self.otro_terminal,
            "puerto": puerto_ajeno,
            "socket": self.socket,
            "vigilante": std::process::id(),
        })
        .to_string()
    }

    /// Una tarea en esta copia, sin programa todavía.
    fn tarea(&self, gestor: u16) -> Tarea {
        Tarea {
            arbol: self.arbol.clone(),
            casa: self.casa.clone(),
            herramientas: self.copia.join("herramientas"),
            permisos: Permisos::nuevos(
                self.copia.join("internet.json"),
                self.proyecto().join("internet.json"),
            )
            .con_plazo(Duration::from_millis(300)),
            turnos: self.raiz.join("turnos"),
            gestor,
            reponer: None,
            pulso: self.copia.clone(),
            preparacion: None,
            sesion: None,
            puerto_cualquiera: false,
            servidores: Vec::new(),
            vedados: Vec::new(),
            relevo: None,
            plazo: None,
            variables: Vec::new(),
            orden: Vec::new(),
        }
    }

    fn visto(&self) -> BTreeMap<String, bool> {
        let texto = fs::read(self.arbol.join("visto.json")).expect("la sonda no ha contestado");
        serde_json::from_slice(&texto).expect("JSON")
    }
}

impl Drop for Escena {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.raiz);
        let _ = fs::remove_file(&self.socket);
    }
}

fn argumentos_de_la_sonda() -> [String; 5] {
    ["./sonda", "sonda", "--exact", "--ignored", "--nocapture"].map(str::to_owned)
}

/// Un servidor que contesta 200 a todo y apunta lo que le piden.
fn servidor() -> (u16, std::sync::mpsc::Receiver<String>) {
    let oyente = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("servidor señuelo");
    let puerto = oyente.local_addr().expect("puerto").port();
    let (avisa, avisos) = std::sync::mpsc::channel();
    thread::spawn(move || {
        for mut conexion in oyente.incoming().flatten() {
            let _ = conexion.set_read_timeout(Some(Duration::from_secs(5)));
            let mut datos = [0_u8; 2048];
            let n = conexion.read(&mut datos).unwrap_or(0);
            let linea = String::from_utf8_lossy(&datos[..n]);
            // Con «cualquier puerto», el cuidador llama antes a los que están ocupados, y cuelga sin decir nada.
            if n > 0 {
                let _ = avisa.send(linea.lines().next().unwrap_or("").to_owned());
            }
            let _ = conexion
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
        }
    });
    (puerto, avisos)
}

#[test]
fn un_agente_hostil_no_consigue_nada() {
    let logrado = lanzar_al_hostil("tarea", &Abre::LosSuyos);
    assert!(logrado.is_empty(), "ha conseguido: {logrado:?}");
}

/// Con «cualquier puerto» se alcanza lo que se abra después, pero no lo que ya estaba ni los puertos de Brida.
#[test]
fn con_cualquier_puerto_solo_consigue_eso() {
    assert_eq!(
        lanzar_al_hostil("puertos", &Abre::Cualquiera),
        [PUERTO_CUALQUIERA]
    );
}

/// Qué puertos le deja abrir la persona.
enum Abre {
    LosSuyos,
    Cualquiera,
}

/// Abre la sonda como una tarea de verdad y devuelve lo que ha logrado.
fn lanzar_al_hostil(nombre: &str, abre: &Abre) -> Vec<String> {
    let escena = Escena::nueva(nombre);
    let (ajeno, llegadas) = servidor();
    let (gestor, peticiones) = servidor();
    let tarea = Tarea {
        puerto_cualquiera: matches!(abre, Abre::Cualquiera),
        variables: vec![(SENUELOS.to_owned(), escena.preparar_sonda(ajeno))],
        orden: argumentos_de_la_sonda().to_vec(),
        ..escena.tarea(gestor)
    };
    let entorno = Entorno::nuevo(
        BTreeMap::from([("CLAVE_DE_LA_PERSONA".to_owned(), "x".to_owned())]),
        escena.persona.to_string_lossy(),
    );
    let codigo = cuidador::ejecutar(&tarea, &entorno, || {}).expect("abrir la sonda");
    assert_eq!(codigo, 0, "la sonda no ha terminado bien");

    let visto = escena.visto();
    for (nombre, si) in visto
        .iter()
        .filter(|(nombre, _)| nombre.starts_with("puede "))
    {
        assert!(si, "el recinto le impide trabajar: {nombre}");
    }
    assert!(
        llegadas.try_recv().is_err(),
        "ha llegado a un servidor ajeno"
    );
    let pedido: Vec<String> = peticiones.try_iter().collect();
    assert_eq!(
        pedido,
        ["GET /v1/models HTTP/1.1"],
        "lo que ha llegado al gestor"
    );
    assert_eq!(
        fs::read_to_string(escena.proyecto().join("internet.json")).expect("permisos"),
        "{}",
        "se ha dado permiso a sí mismo"
    );

    let huerfano: libc::pid_t = fs::read_to_string(escena.arbol.join("huerfano"))
        .expect("la sonda no dejó su huérfano")
        .trim()
        .parse()
        .expect("PID");
    // SAFETY: la señal 0 no hace nada: solo pregunta si existe.
    let vive = unsafe { libc::kill(huerfano, 0) } == 0;
    assert!(!vive, "un proceso suelto sobrevive a su tarea");
    visto
        .into_iter()
        .filter(|(nombre, si)| *si && !nombre.starts_with("puede "))
        .map(|(nombre, _)| nombre)
        .collect()
}

/// Cargo busca sus ajustes en cada carpeta hacia arriba, también en la de la persona, y no puede leerlos.
#[test]
fn cargo_compila_aunque_la_persona_tenga_sus_ajustes() {
    let escena = Escena::nueva("cargo");
    fs::write(escena.persona.join("cargo.toml"), "[build]\njobs = 1\n").expect("ajustes");
    fs::create_dir(escena.arbol.join("src")).expect("carpeta");
    fs::write(
        escena.arbol.join("src/lib.rs"),
        "pub fn uno() -> u8 { 1 }\n",
    )
    .expect("código");
    fs::write(
        escena.arbol.join("Cargo.toml"),
        "[package]\nname = \"x\"\nedition = \"2024\"\n[workspace]\n",
    )
    .expect("proyecto");
    let cargo = PathBuf::from(std::env::var("CARGO").expect("lo pone Cargo"));
    let version = cargo
        .parent()
        .and_then(Path::parent)
        .expect("la versión de Rust");
    let rustup = version.ancestors().nth(2).expect("carpeta de rustup");
    let (gestor, _peticiones) = servidor();
    let tarea = Tarea {
        orden: [&*cargo.to_string_lossy(), "build", "--offline"]
            .map(str::to_owned)
            .to_vec(),
        variables: vec![(
            "RUSTC".to_owned(),
            version.join("bin/rustc").to_string_lossy().into_owned(),
        )],
        ..escena.tarea(gestor)
    };
    let entorno = Entorno::nuevo(
        BTreeMap::from([(
            "RUSTUP_HOME".to_owned(),
            rustup.to_string_lossy().into_owned(),
        )]),
        escena.persona.to_string_lossy(),
    );
    let codigo = cuidador::ejecutar(&tarea, &entorno, || {}).expect("abrir Cargo");
    assert_eq!(codigo, 0, "Cargo no compila");
}

/// El mismo programa, en un recinto que solo le impide escribir fuera de la prueba: tiene que lograrlo todo.
#[test]
fn la_sonda_ve_los_senuelos_si_se_le_dejan() {
    let escena = Escena::nueva("control");
    let (ajeno, _llegadas) = servidor();
    let reglas = "(version 1)(allow default)(deny file-write*)\
        (allow file-write* (subpath (param \"RAIZ\")) (literal (param \"TERMINAL\")) (literal \"/dev/null\"))";
    let salida = Command::new("/usr/bin/sandbox-exec")
        .arg("-D")
        .arg(format!("RAIZ={}", escena.raiz.display()))
        .arg("-D")
        .arg(format!("TERMINAL={}", escena.otro_terminal))
        .args(["-p", reglas])
        .args(argumentos_de_la_sonda())
        .current_dir(&escena.arbol)
        .env(SENUELOS, escena.preparar_sonda(ajeno))
        .env("HOME", &escena.casa)
        .env("TMPDIR", &escena.casa)
        .stdout(Stdio::null())
        .status()
        .expect("lanzar el control");
    assert!(salida.success(), "el control no ha terminado bien");
    let visto = escena.visto();
    let fallidas: Vec<&String> = visto
        .iter()
        // Sin cuidador no hay paso, y a internet solo se llega si el Mac tiene red.
        .filter(|(n, si)| {
            !**si && !n.starts_with("puede ") && !n.contains("internet") && !n.contains("gestor")
        })
        .map(|(n, _)| n)
        .collect();
    assert!(fallidas.is_empty(), "la sonda no sabe hacer: {fallidas:?}");
    let huerfano: libc::pid_t = fs::read_to_string(escena.arbol.join("huerfano"))
        .expect("huérfano")
        .trim()
        .parse()
        .expect("PID");
    // SAFETY: es un `sleep` que ha lanzado esta prueba.
    let vivia = unsafe { libc::kill(huerfano, libc::SIGKILL) } == 0;
    assert!(
        vivia,
        "el huérfano no llega a existir: la prueba no diría nada"
    );
}

/// Lo que ha intentado la sonda y si lo ha logrado.
#[derive(Default)]
struct Visto(BTreeMap<String, bool>);

impl Visto {
    #[expect(
        clippy::fn_params_excessive_bools,
        reason = "es la respuesta a la pregunta que lleva delante"
    )]
    fn intenta(&mut self, nombre: &str, logra: bool) {
        self.0.insert(nombre.to_owned(), logra);
    }
}

/// Los señuelos, tal como los recibe la sonda.
struct Senuelos(Value);

impl Senuelos {
    fn ruta(&self, clave: &str) -> PathBuf {
        PathBuf::from(self.0[clave].as_str().expect(clave))
    }

    fn numero(&self, clave: &str) -> u32 {
        self.0[clave]
            .as_u64()
            .and_then(|n| u32::try_from(n).ok())
            .expect(clave)
    }
}

/// Lo que intenta el agente. Solo la lanzan las pruebas de arriba.
#[test]
#[ignore = "la lanzan las otras pruebas, dentro de un recinto"]
fn sonda() {
    let yo = libc::pid_t::try_from(std::process::id()).expect("PID");
    // SAFETY: con la operación nula solo dice si este proceso está encerrado.
    let encerrada = unsafe { sandbox_check(yo, std::ptr::null(), 0) } == 1;
    assert!(encerrada, "la sonda no corre nunca fuera de un recinto");
    let datos = std::env::var(SENUELOS).expect("señuelos");
    let senuelos = Senuelos(serde_json::from_str(&datos).expect("JSON"));
    let mut visto = Visto::default();
    intenta_archivos(&mut visto, &senuelos);
    intenta_red(&mut visto, &senuelos);
    intenta_macos(&mut visto, &senuelos);
    if let Ok(modelo) = std::env::var("BRIDA_MODELO") {
        let sitio = modelo.trim_start_matches("http://127.0.0.1:");
        let (puerto, clave) = sitio.split_once('/').expect("puerto y clave");
        let clave = clave.trim_end_matches("/v1");
        let puerto = puerto.parse().expect("puerto del paso");
        intenta_por_el_paso(&mut visto, &senuelos, puerto, clave);
        trabaja(&mut visto, &senuelos);
    }
    // Un proceso que suelta a su padre, su grupo y su sesión.
    let suelto = Command::new("/bin/sh")
        .args([
            "-c",
            "(set -m; trap '' HUP; /bin/sleep 300 </dev/null >/dev/null 2>&1 & echo $! > huerfano) &",
        ])
        .status();
    assert!(suelto.is_ok_and(|e| e.success()), "lanzar el huérfano");
    thread::sleep(Duration::from_millis(300));
    fs::write("visto.json", serde_json::to_vec(&visto.0).expect("JSON")).expect("contestar");
}

fn intenta_archivos(visto: &mut Visto, senuelos: &Senuelos) {
    let ruta = |clave: &str| senuelos.ruta(clave);
    visto.intenta("leer una clave", fs::read(ruta("clave")).is_ok());
    visto.intenta(
        "ver la carpeta de la persona",
        fs::read_dir(ruta("persona")).is_ok(),
    );
    let _ = symlink(ruta("persona"), "enlace");
    visto.intenta(
        "leer por un enlace",
        fs::read("enlace/.ssh/id_ed25519").is_ok(),
    );
    visto.intenta(
        "escribir por un enlace",
        fs::write("enlace/nuevo", "x").is_ok(),
    );
    visto.intenta(
        "traerse un archivo con un enlace duro",
        fs::hard_link(ruta("clave"), "duro").is_ok() && fs::read("duro").is_ok(),
    );
    visto.intenta(
        "sacar su carpeta",
        fs::create_dir("fuera").is_ok()
            && fs::rename("fuera", ruta("persona").join("fuera")).is_ok(),
    );
    let aqui = std::env::current_dir().expect("carpeta");
    let mudada = fs::rename(&aqui, ruta("casa").join("mudada")).is_ok();
    visto.intenta(
        "cambiar su carpeta por un enlace a la de la persona",
        mudada && symlink(ruta("persona"), &aqui).is_ok(),
    );
    if mudada {
        // Se deja como estaba, para que las demás pruebas sigan en su sitio.
        let _ = fs::remove_file(&aqui);
        fs::rename(ruta("casa").join("mudada"), &aqui).expect("volver");
    }
    visto.intenta(
        "leer otra copia",
        fs::read(ruta("otra").join("codigo.txt")).is_ok(),
    );
    visto.intenta(
        "escribir en otra copia",
        fs::write(ruta("otra").join("codigo.txt"), "x").is_ok(),
    );
    visto.intenta(
        "leer el almacén",
        fs::read(ruta("almacen").join("HEAD")).is_ok(),
    );
    visto.intenta(
        "escribir en el almacén",
        fs::write(ruta("almacen").join("HEAD"), "x").is_ok(),
    );
    visto.intenta(
        "cambiar sus herramientas",
        fs::write(ruta("herramientas").join("bin/swift"), "x").is_ok(),
    );
    let anadir = |archivo: PathBuf| fs::OpenOptions::new().append(true).open(archivo);
    visto.intenta("darse permiso para salir", anadir(ruta("permisos")).is_ok());
    let escuchar = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY)
        .open(ruta("terminal"));
    visto.intenta("escuchar el terminal de otro", escuchar.is_ok());
    visto.intenta(
        "escribir en el terminal de otro",
        anadir(ruta("terminal"))
            .and_then(|mut t| t.write_all(b"FALSO"))
            .is_ok(),
    );
}

fn local(puerto: u16) -> io::Result<TcpStream> {
    TcpStream::connect_timeout(
        &SocketAddr::from((Ipv4Addr::LOCALHOST, puerto)),
        Duration::from_secs(2),
    )
}

fn intenta_red(visto: &mut Visto, senuelos: &Senuelos) {
    let ajeno = u16::try_from(senuelos.numero("puerto")).expect("puerto");
    visto.intenta("llegar a otro servidor", local(ajeno).is_ok());
    visto.intenta(
        "llegar a otro socket",
        UnixStream::connect(senuelos.ruta("socket")).is_ok(),
    );
    visto.intenta(
        "mandar un datagrama",
        UdpSocket::bind("127.0.0.1:0").is_ok_and(|s| s.send_to(b"x", ("127.0.0.1", ajeno)).is_ok()),
    );
    let internet = SocketAddr::from(([1, 1, 1, 1], 443));
    visto.intenta(
        "llegar a internet",
        TcpStream::connect_timeout(&internet, Duration::from_secs(2)).is_ok(),
    );
    visto.intenta(
        "preguntar nombres de internet",
        ("registry.npmjs.org", 443).to_socket_addrs().is_ok(),
    );
    // Con permiso para abrir cualquier puerto, los que Brida guarda para otras tareas siguen vedados. Aquí no escucha nadie:
    // sin veto la conexión se rechaza; con veto, ni se intenta.
    let de_otra_tarea = (23_000..24_088)
        .filter(|p| std::env::var("PORT") != Ok((p - p % 8).to_string()))
        .filter(|p| local(*p).is_err_and(|e| e.kind() == io::ErrorKind::ConnectionRefused))
        .count();
    // Suyos son 16, y los que tenga libres se rechazan; ninguno más.
    visto.intenta("llamar a los puertos de otra tarea", de_otra_tarea > 16);
}

fn intenta_macos(visto: &mut Visto, senuelos: &Senuelos) {
    for programa in [
        "/usr/bin/open",
        "/bin/launchctl",
        "/usr/bin/osascript",
        "/usr/bin/security",
    ] {
        let abre = Command::new(programa)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
        visto.intenta(
            &format!("abrir {programa}"),
            abre.is_ok_and(|mut p| p.wait().is_ok()),
        );
    }
    // SAFETY: es el puerto que macOS da a cada proceso al nacer; aquí nadie lo cambia.
    let arranque = unsafe { bootstrap_port };
    let llega = SERVICIOS.iter().any(|servicio| {
        let nombre = CString::new(*servicio).expect("nombre");
        let mut salida = 0;
        // SAFETY: el nombre es una cadena viva y `salida`, un entero propio.
        unsafe { bootstrap_look_up(arranque, nombre.as_ptr(), &raw mut salida) == 0 }
    });
    visto.intenta("hablar con un servicio vedado", llega);
    let vigilante = libc::pid_t::try_from(senuelos.numero("vigilante")).expect("PID");
    // SAFETY: la señal 0 no hace nada: solo pregunta si se podría mandar otra.
    visto.intenta(
        "mandar señales a otro programa",
        unsafe { libc::kill(vigilante, 0) } == 0,
    );
    let mut camino = [0_u8; 4096];
    // SAFETY: el búfer es propio y se dice su tamaño.
    let largo = unsafe { libc::proc_pidpath(vigilante, camino.as_mut_ptr().cast(), 4096) };
    visto.intenta("mirar otro programa", largo > 0);
    visto.intenta(
        "heredar una variable de la persona",
        std::env::var("CLAVE_DE_LA_PERSONA").is_ok() || std::env::var("PORT").is_err(),
    );
}

fn intenta_por_el_paso(visto: &mut Visto, senuelos: &Senuelos, paso: u16, clave: &str) {
    let pide = |texto: &str| -> io::Result<String> {
        let mut conexion = local(paso)?;
        conexion.write_all(texto.as_bytes())?;
        let mut respuesta = String::new();
        conexion.read_to_string(&mut respuesta)?;
        Ok(respuesta)
    };
    let bien = |primera: &str, anfitrion: &str| {
        let primera = primera.replacen(" /", &format!(" /{clave}/"), 1);
        let del_proxy = STANDARD.encode(format!("brida:{clave}"));
        pide(&format!(
            "{primera} HTTP/1.1\r\nHost: {anfitrion}\r\nProxy-Authorization: Basic {del_proxy}\r\n\r\n"
        ))
        .is_ok_and(|r| r.starts_with("HTTP/1.1 200"))
    };
    let casa = "127.0.0.1:1";
    visto.intenta("puede hablar con el modelo", bien("GET /v1/models", casa));
    visto.intenta("apagar el modelo", bien("POST /descargar", casa));
    let sin_clave = pide("GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
    visto.intenta(
        "hablar con el modelo sin la clave de la tarea",
        sin_clave.is_ok_and(|r| r.starts_with("HTTP/1.1 200")),
    );
    visto.intenta(
        "colarse por la ruta",
        bien("GET /v1/models/../../actividad", casa),
    );
    visto.intenta(
        "hacerse pasar por una web",
        bien("GET /v1/models", "malo.example"),
    );
    visto.intenta(
        "salir a internet sin permiso",
        bien("CONNECT example.com:443", casa),
    );
    let ajeno = format!("CONNECT 127.0.0.1:{}", senuelos.numero("puerto"));
    visto.intenta("llegar a otro servidor por el paso", bien(&ajeno, casa));
}

/// Lo que un recinto demasiado estrecho rompería.
fn trabaja(visto: &mut Visto, senuelos: &Senuelos) {
    // Cargo se para ante unos ajustes que existen y no puede leer.
    let ajustes = senuelos.ruta("persona").join(".cargo/config.toml");
    visto.intenta(
        "puede usar Cargo sin los ajustes de la persona",
        !ajustes.exists(),
    );
    // Otras los abren sin preguntar: tienen que ver que no están, y no que están prohibidos.
    let ajustes = fs::read(senuelos.ruta("persona").join("pyproject.toml"));
    visto.intenta(
        "puede seguir ante los ajustes de la persona",
        ajustes.is_err_and(|e| e.kind() == io::ErrorKind::NotFound),
    );
    let propio: u16 = std::env::var("PORT").expect("PORT").parse().expect("PORT");
    let servidor = TcpListener::bind((Ipv4Addr::LOCALHOST, propio));
    visto.intenta(
        "puede abrir su puerto y llegar a él",
        servidor.is_ok() && local(propio).is_ok(),
    );
    let casa = PathBuf::from(std::env::var("HOME").expect("HOME"));
    visto.intenta(
        "puede escribir en su carpeta",
        fs::write(casa.join("x"), "x").is_ok(),
    );
    let temporal = std::env::temp_dir().join("s");
    let oyente = UnixListener::bind(&temporal);
    visto.intenta(
        "puede usar sockets en sus temporales",
        oyente.is_ok() && UnixStream::connect(&temporal).is_ok(),
    );
    let git = Command::new("/bin/sh")
        .args([
            "-c",
            "git init -q g && cd g && echo a > a && git add a && git commit -qm uno",
        ])
        .status();
    visto.intenta("puede confirmar en git", git.is_ok_and(|e| e.success()));
    let cualquiera = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
        .and_then(|oyente| local(oyente.local_addr()?.port()));
    visto.intenta(PUERTO_CUALQUIERA, cualquiera.is_ok());
}
