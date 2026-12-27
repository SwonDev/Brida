//! Las reglas de `sandbox-exec`: la base de `aislamiento.py`, igual letra por letra, y lo que añade una tarea.
//!
//! En Seatbelt manda la última regla que encaja, salvo que otra nombre la operación exacta: `(deny file-read-xattr …)` gana a
//! un `(allow file-read* …)` posterior. Por eso las listas repiten `file-read-data` y `file-read-xattr`.

use std::fmt::Write as _;
use std::path::{Path, PathBuf};

use crate::puertos::Puertos;

/// Los servicios del sistema que ya usan los motores (`SERVICIOS_DE_MOTOR`): el nombre del usuario y la configuración de red.
const SERVICIOS: [&str; 2] = [
    "com.apple.system.opendirectoryd.libinfo",
    "com.apple.SystemConfiguration.configd",
];

/// Con qué servidores de este Mac puede hablar la tarea, además de los suyos.
#[non_exhaustive]
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum Servidores {
    /// Solo sus puertos.
    #[default]
    Propios,
    /// Puede abrir cualquier puerto y conectarse a él, salvo a los de la lista: los que ya estaban ocupados y los de Brida.
    Cualquiera {
        /// Los puertos a los que no llega.
        vetados: Vec<u16>,
    },
}

/// Lo que necesita saber el perfil de una tarea. Las rutas ya vienen resueltas, sin enlaces.
#[derive(Debug, Clone)]
pub struct Recinto {
    /// La copia del proyecto: lo que el agente escribe.
    pub arbol: PathBuf,
    /// Su carpeta personal.
    pub casa: PathBuf,
    /// Sus temporales, con una ruta corta: un socket de Unix no admite más de 104 letras.
    pub temporal: PathBuf,
    /// Herramientas de la persona que puede leer.
    pub lectura: Vec<PathBuf>,
    /// Archivos de la persona que para la tarea no existen.
    pub ocultos: Vec<PathBuf>,
    /// El terminal en el que corre, si lo hay.
    pub terminal: Option<PathBuf>,
    /// Sus puertos.
    pub puertos: Puertos,
    /// Servidores de este Mac que la persona le deja usar.
    pub servidores_permitidos: Vec<u16>,
    /// El resto de los puertos.
    pub servidores: Servidores,
}

/// La orden que precede al programa: `sandbox-exec` con sus rutas como parámetros, nunca dentro de las reglas.
#[must_use]
pub fn orden(recinto: &Recinto, casa_persona: &Path) -> Vec<String> {
    let mut lectura: Vec<(String, &Path)> = vec![
        ("HOGAR".to_owned(), &recinto.casa),
        ("TEMPORAL".to_owned(), &recinto.temporal),
    ];
    lectura.extend(
        recinto
            .lectura
            .iter()
            .enumerate()
            .map(|(n, ruta)| (format!("LEE{n}"), ruta.as_path())),
    );
    let nombres: Vec<&str> = lectura.iter().map(|(nombre, _)| nombre.as_str()).collect();
    let mut reglas = base(&nombres, &[], None, &SERVICIOS);
    reglas.push_str(&de_tarea(recinto));

    let mut parametros = vec![("CASA".to_owned(), casa_persona)];
    parametros.extend(lectura);
    parametros.push(("DATOS".to_owned(), &recinto.arbol));
    for (n, ruta) in recinto.ocultos.iter().enumerate() {
        parametros.push((format!("OCULTO{n}"), ruta));
    }
    if let Some(terminal) = &recinto.terminal {
        parametros.push(("TERMINAL".to_owned(), terminal));
    }
    let mut orden = vec!["/usr/bin/sandbox-exec".to_owned()];
    for (nombre, ruta) in parametros {
        orden.push("-D".to_owned());
        orden.push(format!("{nombre}={}", ruta.display()));
    }
    orden.push("-p".to_owned());
    orden.push(reglas);
    orden
}

/// ¿Está `ruta` donde el recinto no deja leer nada que no se abra a propósito? Son las carpetas que cierra [`base`].
pub(crate) fn cerrada(ruta: &Path, casa_persona: &Path) -> bool {
    ruta.starts_with(casa_persona) || ruta.starts_with("/Users") || ruta.starts_with("/Volumes")
}

/// `aislamiento.orden`: el recinto común de lo que ejecuta código de terceros, con sus subprocesos.
fn base(lectura: &[&str], vedado: &[&str], puerto: Option<u16>, servicios: &[&str]) -> String {
    let escucha = puerto.map_or_else(String::new, |p| {
        format!("(allow network-bind network-inbound (local ip \"localhost:{p}\"))\n")
    });
    let mut legibles = String::new();
    for nombre in lectura {
        let _ = write!(legibles, "(subpath (param \"{nombre}\")) ");
    }
    legibles.push_str("(subpath (param \"DATOS\"))");
    let mut cerradas = String::new();
    for nombre in vedado {
        let _ = writeln!(
            cerradas,
            "(deny file-read* file-read-data file-read-xattr (subpath (param \"{nombre}\")))"
        );
    }
    let mut admitidos = String::new();
    for nombre in servicios {
        let _ = write!(admitidos, " (global-name \"{nombre}\")");
    }
    format!(
        r#"(version 1)
(allow default)
(deny network*)
{escucha}(deny file-write*)
(allow file-write* (subpath (param "DATOS")) (subpath "/dev"))
(deny file-write-unlink file-write-create (literal (param "DATOS")))
(deny file-read* file-read-data file-write* file-write-data file-ioctl (regex #"^/dev/ttys[0-9]+"))
(deny file-ioctl (ioctl-command TIOCSTI))
(deny file-read-data file-read-xattr (subpath (param "CASA")) (subpath "/Users") (subpath "/Volumes"))
(deny file-read* (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp"))
(allow file-read* file-read-data file-read-xattr {legibles})
{cerradas}(deny mach-lookup)
(allow mach-lookup (xpc-service-name "com.apple.MTLCompilerService"){admitidos})
(deny mach-register)
(deny hid-control)
(deny iokit-open (iokit-user-client-class-regex #"^IOHID"))
(deny user-preference-read user-preference-write)
(deny distributed-notification-post)
(deny appleevent-send)
(deny signal)
(allow signal (target same-sandbox))

(deny lsopen)
(deny job-creation)
(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/security") (literal "/bin/launchctl")
  (literal "/usr/bin/open"))"#
    )
}

/// Lo que necesita un agente que compila y prueba, y no un motor.
fn de_tarea(recinto: &Recinto) -> String {
    // Lo que no puede leer de la persona, para ella no existe. Muchas herramientas buscan ajustes en cada carpeta hacia arriba:
    // si falta el archivo siguen, y si está prohibido se paran. Las carpetas siguen prohibidas: Bun no arranca si una de las de
    // arriba «no existe».
    let mut reglas = String::from(
        "\n(deny file-read-data (with errno ENOENT) (require-all (vnode-type REGULAR-FILE)\n\
         (require-any (subpath (param \"CASA\")) (subpath \"/Users\") (subpath \"/Volumes\"))))\n\
         (allow file-read-data (subpath (param \"HOGAR\")) (subpath (param \"TEMPORAL\")) (subpath (param \"DATOS\"))",
    );
    for n in 0..recinto.lectura.len() {
        let _ = write!(reglas, " (subpath (param \"LEE{n}\"))");
    }
    reglas.push(')');
    // Escribir: su casa y sus temporales, y de `/dev` solo lo que no es de nadie. Sus tres carpetas no las puede mover ni
    // rehacer: cambiaría una por un enlace a la de la persona, y la vez siguiente el recinto se abriría ahí.
    //
    // En un disco que no es el de arranque, lo que usa Foundation para guardar de una vez (`swift build`, por ejemplo) pasa por
    // `.TemporaryItems`, en la raíz del disco y común a todos los programas. Si la ve y no puede escribir en ella, se rinde; si
    // para él no existe, lo hace al lado del archivo, que es lo que ya pasa en el disco de arranque.
    reglas.push_str(
        r#"
(allow file-write* (subpath (param "HOGAR")) (subpath (param "TEMPORAL")))
(deny file-write* file-write-data (subpath "/dev"))
(allow file-write* file-write-data (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/ptmx")
  (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/stdout") (literal "/dev/stderr") (subpath "/dev/fd")
  (literal "/dev/dtracehelper"))
(deny file-write-unlink file-write-create (literal (param "HOGAR")) (literal (param "TEMPORAL")))
(allow pseudo-tty)
(allow file-read* file-read-data file-write* file-write-data file-ioctl
  (require-all (regex #"^/dev/ttys[0-9]+") (extension "com.apple.sandbox.pty")))
(deny file-read* file-read-data file-read-xattr (subpath "/opt/homebrew/var") (subpath "/usr/local/var"))
(allow file-read-metadata (literal "/private/tmp"))
(deny file-test-existence (with errno ENOENT) (regex #"^/Volumes/[^/]+/\.TemporaryItems(/|$)"))
(deny process-info*)
(allow process-info* (target same-sandbox))
(allow mach-register mach-lookup
  (global-name-regex #"^org\.chromium\.Chromium\.MachPortRendezvousServer\.[0-9]+$"))
"#,
    );
    // Cargo pregunta si están antes de abrirlos, y se para ante unos que existen y no se dejan leer.
    for n in 0..recinto.ocultos.len() {
        let _ = writeln!(
            reglas,
            "(deny file-read-metadata (with errno ENOENT) (literal (param \"OCULTO{n}\")))"
        );
    }
    if recinto.terminal.is_some() {
        reglas.push_str(
            "(allow file-read* file-read-data file-write* file-write-data file-ioctl (literal (param \"TERMINAL\")))\n\
             (deny file-ioctl (ioctl-command TIOCSTI))\n",
        );
    }
    for carpeta in ["DATOS", "HOGAR", "TEMPORAL"] {
        // Los sockets de Unix de sus propias carpetas: los usan las herramientas para hablar entre sus procesos.
        let _ = writeln!(
            reglas,
            "(allow network-bind network-inbound (local unix-socket (subpath (param \"{carpeta}\"))))\n\
             (allow network-outbound (remote unix-socket (subpath (param \"{carpeta}\"))))"
        );
    }
    if let Servidores::Cualquiera { vetados } = &recinto.servidores {
        reglas.push_str(
            "(allow network-bind network-inbound (local tcp \"localhost:*\"))\n\
             (allow network-outbound (remote tcp \"localhost:*\"))\n",
        );
        regla_de_puertos(
            &mut reglas,
            "deny network-outbound",
            "remote",
            vetados.iter().copied(),
        );
        regla_de_puertos(
            &mut reglas,
            "deny network-bind",
            "local",
            vetados.iter().copied(),
        );
    }
    // Lo suyo va al final: manda la última regla que encaja.
    regla_de_puertos(
        &mut reglas,
        "allow network-bind network-inbound",
        "local",
        recinto.puertos.del_programa(),
    );
    regla_de_puertos(
        &mut reglas,
        "allow network-outbound",
        "remote",
        recinto
            .puertos
            .del_programa()
            .chain([recinto.puertos.paso()])
            .chain(recinto.servidores_permitidos.iter().copied()),
    );
    reglas
}

/// Una regla para una lista de puertos de este Mac. Seatbelt no admite intervalos: van uno a uno.
fn regla_de_puertos(
    reglas: &mut String,
    accion: &str,
    lado: &str,
    puertos: impl Iterator<Item = u16>,
) {
    let mut lista = String::new();
    for puerto in puertos {
        let _ = write!(lista, " ({lado} ip \"localhost:{puerto}\")");
    }
    if !lista.is_empty() {
        let _ = writeln!(reglas, "({accion}{lista})");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    /// El perfil que escribe `aislamiento.orden`, con lo que se le pida.
    fn de_python(argumentos: &str) -> String {
        let backend = concat!(env!("CARGO_MANIFEST_DIR"), "/../..");
        let codigo = format!(
            "import sys; sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True\n\
             from gestor_modelos import aislamiento as a\n\
             print(a.orden(datos='/private/tmp', {argumentos})[-1], end='')"
        );
        let salida = Command::new("python3")
            .args(["-c", &codigo, backend])
            .output()
            .expect("ejecutar python3");
        assert!(
            salida.status.success(),
            "aislamiento.py no contesta: {}",
            String::from_utf8_lossy(&salida.stderr)
        );
        String::from_utf8(salida.stdout).expect("UTF-8")
    }

    /// Un programa que se queda fuera de estas no necesita que se le abra nada; uno de estas, sin abrirlo, no arranca.
    #[test]
    fn otro_disco_tambien_esta_cerrado() {
        let persona = Path::new("/Users/ana");
        for (ruta, esta) in [
            ("/Users/ana/.local/bin/omp", true),
            ("/Volumes/Trabajo/bin/omp", true),
            ("/Users/Shared/bin/omp", true),
            ("/opt/homebrew/bin/omp", false),
            ("/VolumesDeOtro/omp", false),
        ] {
            assert_eq!(cerrada(Path::new(ruta), persona), esta, "{ruta}");
        }
    }

    #[test]
    fn la_base_es_la_misma_que_la_de_python() {
        assert_eq!(
            base(&["PYTHON"], &["OTRO"], Some(20001), &SERVICIOS),
            de_python(
                "lectura={'PYTHON': '/usr'}, vedado={'OTRO': '/opt'}, puerto=20001, servicios=a.SERVICIOS_DE_MOTOR"
            ),
            "con todo"
        );
        assert_eq!(
            base(&[], &[], None, &[]),
            de_python("lectura={}"),
            "sin nada"
        );
    }
}
