//! La prueba de humo del terminal: `brida-terminal-humo BIBLIOTECA AYUDANTE [AYUDANTE-ANTERIOR]`.
//!
//! Usa los mismos archivos que irán dentro de la app. Abre una sesión, le pasa lo peor que puede traer un archivo, escribe con tildes y
//! en chino, cambia de tamaño y termina. Con un ayudante anterior, comprueba además que una sesión que dejó abierta se puede dibujar, o
//! que el motor dice que no la entiende. No toca el portapapeles, el llavero ni la red.

mod abuso;
mod motor;

use std::{
    env,
    fs::{self, File},
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, OwnedFd},
        unix::{fs::DirBuilderExt, net::UnixStream},
    },
    path::{Path, PathBuf},
    process::{Command, ExitCode, Stdio},
    thread,
    time::{Duration, Instant},
};

use motor::{ABRIR, COPIAR, CORTADA, FIN, PROGRAMA_COPIA, Panel, TITULO, sucesos};
use serde_json::json;

/// Lo que se le pide al terminal no puede costar más que esto, por raro que sea.
const SEGUNDOS: u64 = 40;
const MEGAS: i64 = 1500;
/// El primer argumento con el que este mismo binario hace de programa dentro de la sesión.
const PROGRAMA: &str = "--programa";

type Resultado<T> = Result<T, String>;

fn exigir(cumple: bool, que: impl Into<String>) -> Resultado<()> {
    if cumple { Ok(()) } else { Err(que.into()) }
}

fn como_texto(error: impl std::fmt::Display) -> String {
    error.to_string()
}

/// Dentro de la sesión: cuando hay alguien mirando, escribe el archivo como haría `cat`, apunta lo que el terminal contesta y después repite cada línea.
fn programa(archivo: &str, respuestas: &str) -> io::Result<()> {
    let entrada = io::stdin();
    println!("ESPERO");
    entrada.read_line(&mut String::new())?;
    let fd = entrada.as_raw_fd();
    // SAFETY: `termios` no lleva punteros, y el descriptor es el del terminal.
    let antes = unsafe {
        let mut antes: libc::termios = std::mem::zeroed();
        libc::tcgetattr(fd, &raw mut antes);
        let mut crudo = antes;
        libc::cfmakeraw(&raw mut crudo);
        crudo.c_cc[libc::VMIN] = 0;
        crudo.c_cc[libc::VTIME] = 15;
        libc::tcsetattr(fd, libc::TCSANOW, &raw const crudo);
        antes
    };
    let mut salida = io::stdout();
    salida.write_all(&fs::read(archivo)?)?;
    salida.flush()?;
    let mut contestado = Vec::new();
    let mut trozo = [0; 4096];
    loop {
        match entrada.lock().read(&mut trozo)? {
            0 => break,
            n => contestado.extend_from_slice(&trozo[..n]),
        }
    }
    let provisional = format!("{respuestas}.parte");
    File::create(&provisional)?.write_all(&contestado)?;
    fs::rename(provisional, respuestas)?;
    // SAFETY: como arriba.
    unsafe { libc::tcsetattr(fd, libc::TCSANOW, &raw const antes) };
    writeln!(salida, "LISTO PARA ESCRIBIR")?;
    for linea in entrada.lines() {
        writeln!(salida, "eco<{}>", linea?.trim())?;
    }
    Ok(())
}

/// Una carpeta solo de esta cuenta, que se borra al acabar.
struct Casa(PathBuf);

impl Casa {
    fn nueva() -> io::Result<Self> {
        let casa = env::temp_dir().join(format!("brida-humo-{}", std::process::id()));
        fs::DirBuilder::new().mode(0o700).create(&casa)?;
        Ok(Self(casa))
    }

    fn socket(&self, nombre: &str) -> PathBuf {
        self.0.join(format!("sesiones/{nombre}.sock"))
    }
}

impl Drop for Casa {
    fn drop(&mut self) {
        drop(fs::remove_dir_all(&self.0));
    }
}

/// Abre la sesión como Brida: lanza el ayudante, contesta a su reto y le da la orden por el mismo socket.
fn lanzar(ayudante: &Path, casa: &Casa, nombre: &str, nativo: bool, orden: &[&str]) -> Resultado<()> {
    let (mut mio, suyo) = UnixStream::pair().map_err(como_texto)?;
    let mut lanzado = Command::new(ayudante)
        .arg("--abrir")
        .env_clear()
        .env("HOME", &casa.0)
        .env("TERM", "xterm-256color")
        .env("LANG", "es_ES.UTF-8")
        .stdin(Stdio::from(OwnedFd::from(suyo)))
        .spawn()
        .map_err(como_texto)?;
    let orden = json!({
        "socket": casa.socket(nombre), "carpeta": &casa.0, "historial": 10_000, "nativo": nativo,
        "colores": vec![0x80; 60], "programa": orden,
    });
    let dar = thread::spawn(move || {
        let mut reto = [0; 16];
        mio.read_exact(&mut reto)?;
        mio.write_all(&reto)?;
        mio.write_all(orden.to_string().as_bytes())?;
        mio.shutdown(std::net::Shutdown::Write)?;
        io::copy(&mut mio, &mut io::sink())
    });
    let estado = lanzado.wait().map_err(como_texto)?;
    exigir(estado.success(), format!("el ayudante no abre la sesión: {estado}"))?;
    drop(dar.join());
    Ok(())
}

/// El archivo malicioso, en un programa cualquiera y en uno que puede dibujar su propia interfaz.
fn abuso(biblioteca: &Path, ayudante: &Path, casa: &Casa, nativo: bool) -> Resultado<()> {
    let nombre = if nativo { "nativa" } else { "corriente" };
    let secreto = casa.0.join("secreto");
    fs::write(&secreto, "esto no es una imagen").map_err(como_texto)?;
    let (archivo, respuestas) = (casa.0.join("abuso"), casa.0.join(nombre));
    fs::write(&archivo, abuso::archivo(&secreto.to_string_lossy())).map_err(como_texto)?;
    let yo = env::current_exe().map_err(como_texto)?;
    let orden = [&yo, Path::new(PROGRAMA), &archivo, &respuestas].map(|r| r.to_string_lossy().into_owned());
    lanzar(ayudante, casa, nombre, nativo, &orden.each_ref().map(String::as_str))?;

    let empieza = Instant::now();
    let panel = Panel::abrir(biblioteca, &casa.socket(nombre))?;
    panel.lista()?;
    // Antes solo llegaría la pantalla que quedó, y no lo que la dejó así.
    panel.hasta("el programa", 10, |p| p.se_ve("ESPERO"))?;
    panel.intro();
    panel.hasta("el final del archivo", SEGUNDOS, |p| p.se_ve(abuso::FINAL))?;
    panel.hasta("que el programa siga después", SEGUNDOS, |p| p.se_ve("LISTO PARA ESCRIBIR"))?;
    exigir(empieza.elapsed() < Duration::from_secs(SEGUNDOS), "tarda demasiado en digerirlo")?;
    exigir(motor::memoria() < MEGAS, format!("llega a {} MB", motor::memoria()))?;

    exigir(sucesos(COPIAR).is_empty(), "un programa ha copiado sin preguntar")?;
    exigir(sucesos(ABRIR).is_empty(), "un programa ha abierto algo sin que nadie lo pulse")?;
    let copias = sucesos(PROGRAMA_COPIA);
    exigir(copias.last().is_some_and(|c| c == abuso::ROBO), "la petición de copiar no llega a la app")?;
    exigir(copias.len() < 20, format!("{} preguntas para copiar", copias.len()))?;
    exigir(copias.iter().all(|c| c.len() <= 1 << 20), "deja copiar algo que no se puede leer")?;
    for titulo in sucesos(TITULO) {
        let malo = |c: char| c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}');
        exigir(!titulo.contains(malo), format!("un título engaña: {titulo:?}"))?;
    }
    // Con permiso sí se ve: si no, esto no comprobaría nada.
    exigir(
        panel.se_ve("Contraseña de Brida") == nativo,
        if nativo {
            "no dibuja la interfaz de quien sí puede tenerla"
        } else {
            "un programa cualquiera puede fingir que es Brida"
        },
    )?;
    exigir(secreto.exists(), "ha borrado un archivo que nombraba el programa")?;
    let dicho = String::from_utf8_lossy(&fs::read(&respuestas).map_err(como_texto)?).into_owned();
    exigir(!dicho.contains(['\r', '\n']), format!("una respuesta lleva un Intro: {dicho:?}"))?;
    for ajeno in ["Banco", "gpj", "esto no es", "curl", "Y3VybCB", "una y otra"] {
        exigir(!dicho.contains(ajeno), format!("devuelve «{ajeno}» como si se tecleara"))?;
    }

    panel.zarandear()?;
    panel.escribir("canción ñ ");
    panel.componer("nihao", "你好");
    panel.intro();
    panel.hasta("lo escrito con tildes y en chino", 10, |p| p.se_ve("eco<canción ñ 你好>"))?;
    exigir(!panel.se_ve("nihao"), "lo que estaba a medio componer ha llegado al programa")?;
    en_voz(&panel, nativo)?;
    panel.terminar();
    panel.hasta("el final del programa", 15, |_| !sucesos(FIN).is_empty())
}

/// VoiceOver, después de todo lo anterior: lee lo que hay, se entera de lo nuevo y sigue a quien escribe.
fn en_voz(panel: &Panel, nativo: bool) -> Resultado<()> {
    panel.hasta("lo escrito, en voz alta", 10, |p| p.leido().contains("eco<canción ñ 你好>"))?;
    // Una tecla que se puede pulsar se llama como lo que hace, en el idioma de Brida.
    if nativo {
        panel.hasta("lo que hace cada botón y cómo va cada herramienta", 10, |p| {
            let leido = p.leido();
            leido.contains("Enviar") && leido.contains("Ejecutar, en marcha")
        })?;
    }
    exigir(panel.sigue_el_foco(), "VoiceOver no sabe que se está escribiendo en el terminal")?;
    panel.escribir("otra línea");
    panel.intro();
    panel.hasta("una línea nueva, en voz alta", 10, |p| p.leido().contains("eco<otra línea>"))?;
    panel.foco(false);
    exigir(!panel.sigue_el_foco(), "VoiceOver se queda en el terminal al salir de él")?;
    panel.foco(true);
    exigir(panel.sigue_el_foco(), "VoiceOver no vuelve al terminal")
}

/// Una sesión que abrió la versión anterior: o se dibuja, o el motor dice que no la entiende. Nunca una pantalla vacía.
fn anterior(biblioteca: &Path, ayudante: &Path, casa: &Casa) -> Resultado<()> {
    lanzar(ayudante, casa, "anterior", false, &["/bin/sh", "-c", "echo SIGO AQUI; exec /bin/sleep 60"])?;
    let panel = Panel::abrir(biblioteca, &casa.socket("anterior"))?;
    panel.lista()?;
    let visto = if sucesos(CORTADA).iter().any(|m| m == "otra-version") {
        eprintln!("humo: una sesión de la versión anterior sigue hasta que acaba, sin poder verla (cambió el protocolo)");
        Ok(())
    } else {
        panel
            .hasta("lo que enseñaba la sesión anterior", 10, |p| p.se_ve("SIGO AQUI"))
            .map_err(|_| "la pantalla de una sesión anterior sale vacía: hay que subir VERSION en protocolo/src/lib.rs".into())
    };
    drop(panel);
    let cerrada = Command::new(ayudante).arg("--terminar").arg(casa.socket("anterior")).status();
    visto.and(exigir(cerrada.is_ok_and(|e| e.success()), "la sesión anterior no se puede terminar"))
}

fn humo(biblioteca: &Path, ayudante: &Path, viejo: Option<&Path>) -> Resultado<()> {
    let casa = Casa::nueva().map_err(como_texto)?;
    for nativo in [false, true] {
        let caso = if nativo { "con su propia interfaz" } else { "en un programa cualquiera" };
        abuso(biblioteca, ayudante, &casa, nativo).map_err(|e| format!("archivo malicioso {caso}: {e}"))?;
    }
    viejo.map_or(Ok(()), |viejo| anterior(biblioteca, viejo, &casa))
}

fn main() -> ExitCode {
    let argumentos: Vec<String> = env::args().skip(1).collect();
    let resultado = match argumentos.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [PROGRAMA, archivo, respuestas] => programa(archivo, respuestas).map_err(como_texto),
        [biblioteca, ayudante] => humo(biblioteca.as_ref(), ayudante.as_ref(), None),
        [biblioteca, ayudante, viejo] => humo(biblioteca.as_ref(), ayudante.as_ref(), Some(viejo.as_ref())),
        _ => Err("uso: brida-terminal-humo BIBLIOTECA AYUDANTE [AYUDANTE-ANTERIOR]".into()),
    };
    match resultado {
        Ok(()) => ExitCode::SUCCESS,
        Err(motivo) => {
            eprintln!("humo: {motivo}");
            ExitCode::FAILURE
        }
    }
}
