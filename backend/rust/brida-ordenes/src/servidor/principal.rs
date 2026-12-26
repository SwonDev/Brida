//! El arranque y la parada del gestor (`main` del original desde la marca de parada).
//!
//! Cuando llega aquí, el gestor ya está construido y todo lo que haría derivar ya está comprobado:
//! en el original eso pasa al importar el módulo, antes de `main`. A partir de la marca de parada,
//! cada paso tiene efecto, y los tres primeros se pueden repetir. El orden es el del original:
//! 1. borra la marca de parada de una vida anterior;
//! 2. espera hasta 20 s a que se vaya un gestor que sigue vivo, y si no se va sale con 0;
//! 3. recoge un servidor de modelos huérfano en su puerto de backend;
//! 4. toma el turno de todos los gestores, que suelta al publicar, y cede al original si su puerto o el de su backend están ocupados, y si no abre el suyo;
//! 5. borra la marca de inicio anterior (y sale con 1 si no puede), escribe el pidfile (0600) y la
//!    marca de inicio nueva, que asocia el PID a su arranque para que nadie confunda con este gestor
//!    un proceso que herede el PID; sirve el socket de sesiones, escribe `instancias.json` y anota
//!    el arranque;
//! 6. sirve HTTP ([`Oyente`]) hasta `SIGTERM` o `SIGINT`, y entonces deja de aceptar conexiones,
//!    para el backend sin esperar más de 1,5 s a que se suelte una carga en curso, borra el socket,
//!    el pidfile y las marcas, y sale con 0 si la parada era pedida o con 128 + la señal si no.

use std::io::Write as _;
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, mpsc};
use std::time::Duration;

use brida_nucleo::puertos_gestores::Programa;
use brida_nucleo::tabla_procesos::{self, OpcionesPs};
use brida_nucleo::{Cerrojo, json_py, libproc, puertos, puertos_gestores};
use serde_json::{Map, Value, json};

use super::gestor::{Gestor, servir_sesiones};
use super::http::Senales;
use super::oyente::Oyente;
use super::proxy::clase_io;
use super::simulado::{Entero, int_py};
use super::{ajenos, huella};
use crate::py;

/// Una fila de `INSTANCIAS`, con los puertos que usa este arranque.
pub(super) struct Fila {
    pub(super) nombre: String,
    pub(super) puerto: u16,
    pub(super) backend: u16,
    pub(super) carpeta: PathBuf,
    pub(super) base: String,
}

/// Lo que el arranque necesita saber de la instancia.
pub(super) struct Arranque<'a> {
    /// La fila de esta instancia.
    pub(super) propia: &'a Fila,
    /// Todas las filas, en el orden de `INSTANCIAS`: las que falten en `instancias.json` se añaden.
    pub(super) todas: &'a [Fila],
    /// `SOCKET`, el socket de sesiones.
    pub(super) socket: &'a Path,
}

/// Cede al original: el pidfile dice algo que solo `int()` de Python lee.
pub(super) const CEDE: u8 = 3;

/// Cada cuánto se insiste en poner el puerto a un programa que sigue con el de antes.
const REINTENTO_PROGRAMAS: Duration = Duration::from_mins(5);

/// Lo que la parada espera a `parar_todo` antes de mandar `SIGTERM` al backend por su PID.
const PLAZO_PARADA: Duration = Duration::from_millis(1500);

/// `main` desde la marca de parada; `atender` atiende cada conexión HTTP. Devuelve el código de
/// salida, o [`CEDE`] antes de publicar nada.
pub(super) fn arrancar(
    gestor: &Arc<Gestor>,
    arranque: &Arranque<'_>,
    atender: impl Fn(&TcpStream) + Send + Sync + 'static,
) -> u8 {
    let Fila {
        nombre,
        puerto,
        backend,
        carpeta,
        base,
    } = arranque.propia;
    let pidfile = carpeta.join(format!("{base}.pid"));
    let parada = carpeta.join(format!("{base}.pid.parada"));
    let inicio = carpeta.join(format!("{base}.pid.inicio"));
    if leer_pid(&pidfile) == Pid::Cede {
        return CEDE;
    }
    let _ = std::fs::remove_file(&parada);
    // El turno del original: launchd y un lanzador a la vez no levantan dos gestores de la instancia.
    let Ok(turno) = Cerrojo::tomar(&carpeta.join(format!("{base}.pid.turno"))) else {
        return CEDE;
    };
    // Un gestor relanzado (kickstart -k, actualización) puede tener al anterior cerrándose aún.
    for _ in 0..40 {
        if !ya_hay_uno(&pidfile) {
            break;
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    if ya_hay_uno(&pidfile) {
        gestor.log("ya hay un gestor vivo; no arranco otro");
        return 0;
    }
    recoger_backend_huerfano(gestor, *backend);
    // El turno de todos los gestores, desde que se miran los puertos hasta que se publican.
    let Ok(eleccion) = puertos_gestores::turno_de_eleccion(gestor.home()) else {
        return CEDE;
    };
    // Con un puerto ocupado, el original espera al gestor anterior o se muda.
    if [*puerto, *backend].into_iter().any(puertos::ocupado) {
        return CEDE;
    }
    let Ok(oyente) = TcpListener::bind(("127.0.0.1", *puerto)) else {
        return CEDE;
    };
    match std::fs::remove_file(&inicio) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
            let texto = os_py(&error, &[&inicio]);
            gestor.log(&format!(
                "no pude retirar la marca de inicio anterior: {texto}"
            ));
            return 1;
        }
        _ => {}
    }
    if let Err(error) = escribir_pidfile(&pidfile) {
        let _ = writeln!(std::io::stderr(), "{}: {error}", pidfile.display());
        return 1;
    }
    escribir_marca_inicio(gestor, &inicio);
    // Desde aquí, los hilos nacen con las señales de parada bloqueadas: las espera `sigwait`.
    let Some(senales) = Senales::bloquear(&[libc::SIGTERM, libc::SIGINT]) else {
        return 1;
    };
    if let Err(error) = servir_sesiones(gestor, arranque.socket) {
        let _ = writeln!(std::io::stderr(), "{}: {error}", arranque.socket.display());
        return 1;
    }
    escribir_registro(gestor, arranque);
    gestor.log(&format!(
        "gestor «{nombre}» en 127.0.0.1:{puerto} · backend en {backend} · {} modelos en el catálogo",
        gestor.catalogo().len()
    ));
    drop(eleccion);
    drop(turno);
    configurar_programas(gestor, nombre, *puerto);
    let Ok(oyente) = Oyente::servir(oyente, Arc::clone(gestor), atender) else {
        return 1;
    };
    let senal = senales.esperar();
    let pedida = parada.exists();
    let nombre_senal = if senal == libc::SIGINT {
        "SIGINT"
    } else {
        "SIGTERM"
    };
    let marca = if pedida { " (parada pedida)" } else { "" };
    gestor.log(&format!("apagando por {nombre_senal}{marca}"));
    oyente.cerrar();
    parar_con_plazo(gestor);
    for ruta in [arranque.socket, &pidfile, &inicio, &parada] {
        match std::fs::remove_file(ruta) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                let texto = os_py(&error, &[ruta]);
                gestor.log(&format!("no se pudo retirar {}: {texto}", ruta.display()));
            }
            _ => {}
        }
    }
    // `codigo_de_parada`: con la parada pedida por `--parar`, 0; si no, 128 + la señal, para que
    // launchd relance el gestor.
    if pedida {
        0
    } else {
        u8::try_from(128 + senal).unwrap_or(u8::MAX)
    }
}

/// Lo que da `int(open(PIDFILE).read().strip())`.
#[derive(PartialEq, Eq)]
enum Pid {
    Valor(i64),
    /// No se abre, no es UTF-8 o `int()` lanzaría.
    Ninguno,
    /// Solo `int()` de Python lo lee igual (cifras o espacios no ASCII).
    Cede,
}

fn leer_pid(pidfile: &Path) -> Pid {
    let Ok(texto) = std::fs::read_to_string(pidfile) else {
        return Pid::Ninguno;
    };
    match int_py(&texto) {
        Entero::Valor(pid) => Pid::Valor(pid),
        Entero::Invalido => Pid::Ninguno,
        Entero::Deriva if texto.is_ascii() => Pid::Ninguno,
        Entero::Deriva => Pid::Cede,
    }
}

/// `ya_hay_uno()`: `os.kill(pid, 0)` con el PID del pidfile. Como en el original, 0 y los negativos
/// también se preguntan (a un grupo); un PID que no cabe en `pid_t` cuenta como que no hay ninguno.
fn ya_hay_uno(pidfile: &Path) -> bool {
    let Pid::Valor(pid) = leer_pid(pidfile) else {
        return false;
    };
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    // SAFETY: la señal 0 no se entrega: solo comprueba que hay a quién mandársela.
    unsafe { libc::kill(pid, 0) == 0 }
}

/// `recoger_backend_huerfano()`: un servidor de modelos que escucha en el puerto del backend sin
/// gestor (porque el anterior murió de SIGKILL) se para aquí con TERM, TERM y KILL. Solo se toca un
/// proceso que cumpla las dos cosas: escuchar en ese puerto y llamarse como un servidor de modelos.
fn recoger_backend_huerfano(gestor: &Gestor, backend: u16) {
    let lsof = OpcionesPs {
        plazo: Duration::from_secs(10),
        ..OpcionesPs::default()
    };
    let lsof_bin = tabla_procesos::ruta_lsof(gestor.rutas());
    let salida = tabla_procesos::salida_ps(
        &[
            lsof_bin.as_str(),
            "-n",
            "-P",
            &format!("-iTCP:{backend}"),
            "-sTCP:LISTEN",
            "-t",
        ],
        &lsof,
    );
    // Si `lsof` no contesta, lo dice el núcleo: con el huérfano ahí, el gestor no podría cargar nada.
    let salida = salida.unwrap_or_else(|_| {
        let pids = libproc::oyentes(backend).unwrap_or_default();
        let pids: Vec<String> = pids.iter().map(ToString::to_string).collect();
        pids.join(" ")
    });
    let ps = OpcionesPs {
        plazo: Duration::from_secs(5),
        ..OpcionesPs::default()
    };
    // `lsof -t` solo escribe PID en cifras ASCII; lo demás no es un PID para `ps` y se salta, como
    // el `ValueError` del original.
    for texto in salida.split(|c: char| c.is_ascii_whitespace()) {
        let Entero::Valor(pid) = int_py(texto) else {
            continue;
        };
        // Un PID negativo hace fallar a `ps`, que no escribe nada: no se llama así.
        let Ok(consulta) = u32::try_from(pid) else {
            continue;
        };
        let comm = tabla_procesos::programa_de(consulta, "ps", &ps);
        let comm = comm.trim_matches(py::espacio);
        let nombre = comm.rsplit('/').next().unwrap_or_default();
        if !ajenos::SERVIDORES_DE_MODELOS.contains(&nombre)
            && nombre != "sushi"
            && nombre != ajenos::BINARIO_UZU
        {
            continue;
        }
        gestor.log(&format!(
            "recojo un backend huérfano en {backend} (pid {texto}, {nombre})"
        ));
        parar_huerfano(consulta);
    }
}

/// TERM (3 s), TERM (5 s) y KILL (2 s), hasta que muera.
fn parar_huerfano(pid: u32) {
    let Ok(pid_t) = libc::pid_t::try_from(pid) else {
        return;
    };
    for (senal, segundos) in [(libc::SIGTERM, 3), (libc::SIGTERM, 5), (libc::SIGKILL, 2)] {
        // SAFETY: `kill` recibe el PID de un servidor de modelos que escucha en el puerto propio.
        if unsafe { libc::kill(pid_t, senal) } != 0 {
            break;
        }
        for _ in 0..segundos * 4 {
            if !ajenos::proceso_vivo(pid) {
                break;
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        if !ajenos::proceso_vivo(pid) {
            break;
        }
    }
}

/// Espera acotada a que muera `pid`, recogiéndolo si es hijo: `proceso_vivo` consulta con
/// `waitpid(WNOHANG)`, que recoge al hijo ya muerto (un zombi responde a `kill(pid, 0)`), y con
/// `kill(pid, 0)` cubre lo que no es hijo o ya lo recogió otro. Sondea cada 50 ms: el plazo es corto
/// y así no queda un hilo bloqueado esperando a un PID que quizá no sea hijo.
fn esperar_muerte_parada(pid: libc::pid_t, segundos: u64) -> bool {
    let Ok(pid_u32) = u32::try_from(pid) else {
        return false;
    };
    let vueltas = segundos.saturating_mul(20).max(1);
    for _ in 0..vueltas {
        if !ajenos::proceso_vivo(pid_u32) {
            return true;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    !ajenos::proceso_vivo(pid_u32)
}

/// `_parar_con_plazo(gestor, 1.5)`: `parar_todo` en otro hilo, para que una carga que retiene el
/// cerrojo de las operaciones no bloquee la salida. Si no termina a tiempo, el backend recibe
/// `SIGTERM` por su PID y la salida espera a que muera (con segundo SIGTERM y SIGKILL si no).
fn parar_con_plazo(gestor: &Arc<Gestor>) {
    let (hecho, espera) = mpsc::channel::<()>();
    let parador = Arc::clone(gestor);
    let lanzado = std::thread::Builder::new()
        .name("parar-gestor".into())
        .spawn(move || {
            parador.parar_todo();
            drop(hecho);
        });
    if lanzado.is_err() {
        gestor.log("no se pudo parar el backend al cerrar: RuntimeError: can't start new thread");
        return;
    }
    if espera.recv_timeout(PLAZO_PARADA) != Err(mpsc::RecvTimeoutError::Timeout) {
        return;
    }
    gestor.log("parar_todo no terminó en 1.5 s; envío SIGTERM al backend por PID");
    // El backend de la instancia es siempre un hijo propio: los servidores externos van aparte
    // como dedicados, así que no hay `backend_externo` ni PID ajeno que proteger.
    let Some(pid) = gestor.pid() else {
        gestor.log("no hay PID de backend válido para parar sin el cerrojo");
        return;
    };
    let Ok(pid_t) = libc::pid_t::try_from(pid) else {
        gestor.log("no hay PID de backend válido para parar sin el cerrojo");
        return;
    };
    // SAFETY: `kill` recibe el PID del hijo que el gestor lanzó como backend.
    if unsafe { libc::kill(pid_t, libc::SIGTERM) } != 0 {
        let error = std::io::Error::last_os_error();
        let texto = os_py(&error, &[]);
        gestor.log(&format!(
            "no se pudo enviar SIGTERM al backend {pid} al cerrar: {texto}"
        ));
        return;
    }
    // La salida no puede dejar al backend vivo: se espera a que muera y, si no, se escala como en `parar_backend`.
    if esperar_muerte_parada(pid_t, 3) {
        return;
    }
    gestor.log("el backend no murió con el SIGTERM de la parada; envío el segundo SIGTERM");
    // SAFETY: el PID es el del hijo que sigue sin morir tras el primer SIGTERM.
    if unsafe { libc::kill(pid_t, libc::SIGTERM) } != 0 {
        return;
    }
    if esperar_muerte_parada(pid_t, 8) {
        return;
    }
    gestor.log("no murió con dos SIGTERM; SIGKILL");
    // SAFETY: el PID es el del hijo que sigue sin morir tras dos SIGTERM.
    if unsafe { libc::kill(pid_t, libc::SIGKILL) } != 0 {
        return;
    }
    esperar_muerte_parada(pid_t, 5);
}

/// `escribir_marca_inicio()`: `{"pid": …, "inicio": …}` con el arranque del proceso según el
/// sistema (`ri_proc_start_abstime`), solo para el usuario, por un temporal que se sustituye.
fn escribir_marca_inicio(gestor: &Gestor, inicio: &Path) {
    let pid = std::process::id();
    let temporal = PathBuf::from(format!("{}.{pid}.tmp", inicio.display()));
    let escrito = huella::rusage(pid)
        .map(|info| info.ri_proc_start_abstime)
        .ok_or_else(|| {
            "RuntimeError: el sistema no devolvió la marca de inicio del gestor".to_owned()
        })
        .and_then(|marca| {
            if let Some(padre) = inicio.parent() {
                std::fs::create_dir_all(padre).map_err(|e| os_py(&e, &[padre]))?;
            }
            let texto = format!("{{\"pid\": {pid}, \"inicio\": {marca}}}\n");
            std::fs::write(&temporal, texto).map_err(|e| os_py(&e, &[&temporal]))?;
            std::fs::set_permissions(&temporal, std::fs::Permissions::from_mode(0o600))
                .map_err(|e| os_py(&e, &[&temporal]))?;
            std::fs::rename(&temporal, inicio).map_err(|e| os_py(&e, &[&temporal, inicio]))
        });
    let Err(texto) = escrito else {
        return;
    };
    gestor.log(&format!(
        "no pude registrar la marca de inicio del gestor: {texto}"
    ));
    match std::fs::remove_file(&temporal) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
            let texto = os_py(&error, &[&temporal]);
            gestor.log(&format!(
                "no pude retirar el temporal de la marca de inicio: {texto}"
            ));
        }
        _ => {}
    }
}

/// `f"{type(error).__name__}: {error}"` de un `OSError` de Python.
fn os_py(error: &std::io::Error, rutas: &[&Path]) -> String {
    format!("{}: {}", clase_io(error), texto_os(error, rutas))
}

/// El pidfile con el PID propio, solo para el usuario.
fn escribir_pidfile(pidfile: &Path) -> std::io::Result<()> {
    std::fs::write(pidfile, std::process::id().to_string())?;
    std::fs::set_permissions(pidfile, std::fs::Permissions::from_mode(0o600))
}

/// `configurar_programas()`: con un puerto que no es el de fábrica, los programas de la instancia
/// tienen que llevarlo escrito. Va en otro hilo: el gestor ya atiende.
fn configurar_programas(gestor: &Arc<Gestor>, instancia: &str, puerto: u16) {
    let de_fabrica = puertos_gestores::FABRICA.iter().find(|f| f.0 == instancia);
    if de_fabrica.is_none_or(|fila| fila.1 == puerto) {
        return;
    }
    let ordenes: &[&str] = match instancia {
        "mcode" => &["mcode-config", "modelos-harness-extra"],
        "omp" => &["omp-modelos"],
        "gentle-shell" => &["gentle-shell-config"],
        "programar" => &["programar-modelos"],
        "dsh" => &["modelos-harness-extra"],
        _ => &[],
    };
    let gestor = Arc::clone(gestor);
    let instancia = instancia.to_owned();
    // Sin el hilo se quedan como estaban: cada programa los vuelve a mirar al abrirse.
    let _ = std::thread::Builder::new()
        .name("configurar-programas".into())
        .spawn(move || {
            while !poner_puerto(&gestor, &instancia, puerto, ordenes) {
                std::thread::sleep(REINTENTO_PROGRAMAS);
            }
        });
}

/// Una pasada de los configuradores. `false` si el programa de la instancia se usa en este Mac y
/// sigue con el puerto de antes: queda anotado en `instancias.json`, y Ajustes lo enseña.
fn poner_puerto(gestor: &Gestor, instancia: &str, puerto: u16, ordenes: &[&str]) -> bool {
    let mut programa = Programa::AlDia;
    for (n, orden) in ordenes.iter().enumerate() {
        let mut comando = Command::new(crate::paquete::orden_vecina(orden));
        let hecho = brida_nucleo::con_plazo(&mut comando, Duration::from_secs(300));
        let escrito = hecho.is_ok_and(|h| {
            h.is_some_and(|t| {
                t.codigo == 0 || t.codigo == i32::from(crate::programar_modelos::RC_APLAZADA)
            })
        });
        if !escrito {
            gestor.log(&format!(
                "{orden} no pudo poner el puerto {puerto} en la configuración de su programa"
            ));
            if n == 0 && puertos_gestores::usa_el_programa(gestor.home(), instancia) {
                programa = Programa::Pendiente;
            }
        }
    }
    let _ = puertos_gestores::anotar_pendiente(gestor.home(), instancia, programa, texto_registro);
    programa == Programa::AlDia
}

/// El texto de `instancias.json`, como lo escribe el original.
fn texto_registro(registro: &Value) -> String {
    let mut texto = json_py::a_ascii(&json_py::volcar_con_sangria(registro, 2));
    texto.push('\n');
    texto
}

/// `escribir_registro()`: publica en `instancias.json` el puerto, el backend y los archivos de esta
/// instancia, para los programas, el vigilante y los verificadores.
fn escribir_registro(gestor: &Gestor, arranque: &Arranque<'_>) {
    let mut datos = Map::new();
    for fila in arranque.todas {
        let ruta = |sufijo: &str| format!("{}/{}{sufijo}", fila.carpeta.display(), fila.base);
        datos.insert(
            fila.nombre.clone(),
            json!({
                "puerto": fila.puerto,
                "backend": fila.backend,
                "pid": ruta(".pid"),
                "socket": ruta(".sock"),
                "inicio": ruta(".pid.inicio"),
                "log": ruta(".log"),
            }),
        );
    }
    let home = gestor.home();
    let propia = &arranque.propia.nombre;
    if let Err(error) = puertos_gestores::publicar(home, &datos, propia, texto_registro) {
        let archivo = puertos_gestores::archivo(home);
        gestor.log(&format!("no pude escribir {}: {error}", archivo.display()));
    }
}

/// `str(error)` de un `OSError` de Python: `[Errno N] <strerror>`, con `: '<ruta>'` si lleva ruta
/// y `-> '<destino>'` si lleva dos.
fn texto_os(error: &std::io::Error, rutas: &[&Path]) -> String {
    let Some(numero) = error.raw_os_error() else {
        return error.to_string();
    };
    let descripcion = std::io::Error::from_raw_os_error(numero).to_string();
    let descripcion = descripcion
        .split_once(" (os error")
        .map_or(descripcion.as_str(), |(d, _)| d);
    if rutas.is_empty() {
        return format!("[Errno {numero}] {descripcion}");
    }
    let rutas: Vec<String> = rutas
        .iter()
        .map(|r| py::repr(&r.to_string_lossy()))
        .collect();
    format!("[Errno {numero}] {descripcion}: {}", rutas.join(" -> "))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_pidfile_se_lee_como_int_de_python() {
        let carpeta = std::env::temp_dir().join(format!("brida-pid-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).expect("carpeta");
        let pidfile = carpeta.join("g.pid");
        for (texto, esperado) in [
            (" 12_3\n", Pid::Valor(123)),
            ("+7", Pid::Valor(7)),
            ("12a", Pid::Ninguno),
            ("", Pid::Ninguno),
            ("99999999999999999999999", Pid::Ninguno),
            ("\u{663}", Pid::Cede),
        ] {
            std::fs::write(&pidfile, texto).expect("pidfile");
            assert!(leer_pid(&pidfile) == esperado, "{texto:?}");
        }
        std::fs::remove_dir_all(&carpeta).expect("limpieza");
        assert!(leer_pid(&pidfile) == Pid::Ninguno);
    }
}
