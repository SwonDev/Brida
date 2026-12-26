//! Ejecución de procesos sin shell: argv explícito y salida acotada por flujo.

use std::io::{self, Read};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;

use crate::Error;

/// Salida de un proceso terminado: código de salida, stdout y stderr.
///
/// El código es `None` si el proceso murió por señal o fue terminado por el límite de salida.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Salida {
    /// Código de salida del proceso; `None` si murió por señal o fue terminado.
    pub codigo: Option<i32>,
    /// Lo que el proceso escribió en stdout.
    pub stdout: Vec<u8>,
    /// Lo que el proceso escribió en stderr.
    pub stderr: Vec<u8>,
}

/// Ejecuta `programa` con `args` como argv explícito (sin shell) y limita la salida de cada
/// flujo a `limite` bytes. Lee stdout y stderr a la vez; si algún flujo supera el límite,
/// termina el proceso y falla, sin dejar descriptores colgados.
///
/// # Errors
///
/// `Io` si el programa no se pudo lanzar, leer o esperar; `SalidaExcedida` si la salida de
/// algún flujo supera `limite` bytes.
///
/// # Panics
///
/// No panics: el veneno de un mutex se convierte en `Error`, y el pánico de un hilo lector
/// se recoge y se reporta como error.
pub fn ejecutar(programa: &str, args: &[&str], limite: usize) -> Result<Salida, Error> {
    let mut child = Command::new(programa)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|causa| Error::io("al lanzar el proceso", causa))?;
    let stdout = child.stdout.take().ok_or_else(|| {
        Error::io(
            "Stdio::piped no dejó el stdout disponible",
            io::Error::other("stdout ausente"),
        )
    })?;
    let stderr = child.stderr.take().ok_or_else(|| {
        Error::io(
            "Stdio::piped no dejó el stderr disponible",
            io::Error::other("stderr ausente"),
        )
    })?;
    let proceso = Arc::new(Mutex::new(Some(child)));
    let excedido = Arc::new(AtomicBool::new(false));
    let (unido_stdout, unido_stderr) = thread::scope(|ámbitos| {
        let lector_stdout = ámbitos.spawn(|| leer_acotado(stdout, limite, &excedido, &proceso));
        let lector_stderr = ámbitos.spawn(|| leer_acotado(stderr, limite, &excedido, &proceso));
        (lector_stdout.join(), lector_stderr.join())
    });
    // El proceso se recoge siempre, incluso si algún flujo falló al leerse.
    let codigo = recoger(&proceso)?;
    let stdout = despues_del_hilo(unido_stdout, "stdout")?;
    let stderr = despues_del_hilo(unido_stderr, "stderr")?;
    if excedido.load(Ordering::Relaxed) {
        return Err(Error::SalidaExcedida { limite });
    }
    Ok(Salida {
        codigo,
        stdout,
        stderr,
    })
}

/// Ejecuta `orden` (con stdout y stderr capturados) y espera como mucho `espera`; si no termina,
/// lo mata y falla. Es el `subprocess.run(..., capture_output=True, timeout=...)` del original.
///
/// # Errors
///
/// `Io` si no se pudo lanzar o leer, o si se agotó la espera.
pub fn con_espera(orden: &mut Command, espera: std::time::Duration) -> Result<Salida, Error> {
    match con_plazo(orden, espera) {
        Ok(Some(t)) => Ok(Salida {
            codigo: (t.codigo >= 0).then_some(t.codigo),
            stdout: t.stdout,
            stderr: t.stderr,
        }),
        Ok(None) => Err(Error::io(
            "al esperar el proceso",
            io::Error::new(io::ErrorKind::TimedOut, "tiempo agotado"),
        )),
        Err(Plazo::Lanzar(causa)) => Err(Error::io("al lanzar el proceso", causa)),
        Err(Plazo::Esperar(causa)) => Err(Error::io("al esperar el proceso", causa)),
    }
}

/// Un proceso que terminó dentro de su plazo, con su salida sin decodificar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Terminado {
    /// `returncode` de Python: el código de salida, o la señal en negativo si murió por una.
    pub codigo: i32,
    /// Lo que escribió en stdout.
    pub stdout: Vec<u8>,
    /// Lo que escribió en stderr.
    pub stderr: Vec<u8>,
}

/// Por qué [`con_plazo`] no pudo dar un resultado.
#[derive(Debug)]
#[non_exhaustive]
pub enum Plazo {
    /// No se pudo lanzar: el `OSError` que levantaría `subprocess.Popen`.
    Lanzar(io::Error),
    /// No se pudo esperar al proceso ya lanzado.
    Esperar(io::Error),
}

/// `subprocess.run(orden, capture_output=True, timeout=espera)` con stdout y stderr en bytes:
/// `Ok(None)` si se agotó el plazo, y entonces el proceso ya está muerto y recogido. Los dos
/// flujos se leen a la vez, en hilos aparte, para que ninguno llene su tubería.
///
/// # Errors
///
/// [`Plazo`] si no se pudo lanzar o esperar.
pub fn con_plazo(
    orden: &mut Command,
    espera: std::time::Duration,
) -> Result<Option<Terminado>, Plazo> {
    use std::os::unix::process::ExitStatusExt as _;
    let mut hijo = orden
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(Plazo::Lanzar)?;
    let salida = leer_todo(hijo.stdout.take());
    let errores = leer_todo(hijo.stderr.take());
    let limite = std::time::Instant::now() + espera;
    let estado = loop {
        match hijo.try_wait() {
            Ok(Some(estado)) => break estado,
            Ok(None) if std::time::Instant::now() < limite => {
                thread::sleep(std::time::Duration::from_millis(20));
            }
            Ok(None) => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                return Ok(None);
            }
            Err(causa) => return Err(Plazo::Esperar(causa)),
        }
    };
    let codigo = estado
        .code()
        .or_else(|| estado.signal().map(|s| -s))
        .unwrap_or(-1);
    Ok(Some(Terminado {
        codigo,
        stdout: salida.join().unwrap_or_default(),
        stderr: errores.join().unwrap_or_default(),
    }))
}

/// Lee un flujo entero en un hilo aparte (vacío si no hay flujo).
fn leer_todo<R: Read + Send + 'static>(flujo: Option<R>) -> thread::JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut datos = Vec::new();
        if let Some(mut f) = flujo {
            let _ = f.read_to_end(&mut datos);
        }
        datos
    })
}

/// Lee un flujo hasta el final o hasta superar `limite`; al superarlo marca el fallo y
/// termina el proceso para que el otro flujo pueda cerrar.
fn leer_acotado(
    mut flujo: impl Read,
    limite: usize,
    excedido: &Arc<AtomicBool>,
    proceso: &Arc<Mutex<Option<Child>>>,
) -> Result<Vec<u8>, Error> {
    let mut contenido = Vec::new();
    let mut trozo = [0u8; 8192];
    loop {
        let leidos = loop {
            match flujo.read(&mut trozo) {
                Ok(leidos) => break leidos,
                Err(causa) if causa.kind() == io::ErrorKind::Interrupted => {}
                Err(causa) => return Err(Error::io("al leer la salida del proceso", causa)),
            }
        };
        if leidos == 0 {
            return Ok(contenido);
        }
        if leidos > limite - contenido.len() {
            excedido.store(true, Ordering::Relaxed);
            let mut candado = proceso.lock().map_err(|_| {
                Error::io(
                    "al bloquear el cerrojo interno",
                    io::Error::other("cerrojo interno envenenado"),
                )
            })?;
            if let Some(child) = candado.as_mut() {
                let _ = child.kill();
            }
            return Err(Error::SalidaExcedida { limite });
        }
        contenido.extend_from_slice(&trozo[..leidos]);
    }
}

/// Espera y recoge el proceso; `None` si ya fue terminado por el límite de salida.
fn recoger(proceso: &Arc<Mutex<Option<Child>>>) -> Result<Option<i32>, Error> {
    let mut candado = proceso.lock().map_err(|_| {
        Error::io(
            "al bloquear el cerrojo interno",
            io::Error::other("cerrojo interno envenenado"),
        )
    })?;
    match candado.as_mut() {
        Some(child) => Ok(child
            .wait()
            .map(|estado| estado.code())
            .map_err(|causa| Error::io("al esperar el proceso", causa))?),
        None => Ok(None),
    }
}

/// Separa el resultado de unirse a un hilo lector de su propia lectura.
fn despues_del_hilo<T>(
    unido: Result<Result<Vec<u8>, Error>, T>,
    flujo: &str,
) -> Result<Vec<u8>, Error> {
    match unido {
        Ok(resultado) => resultado,
        Err(_) => Err(Error::io(
            format!("el hilo de lectura de {flujo} panicó"),
            std::io::Error::other("pánico del hilo de lectura"),
        )),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn ejecuta_con_argv_explícito_y_devuelve_su_salida() {
        let salida = ejecutar("/bin/echo", &["hola"], 4096).unwrap();
        assert_eq!(
            salida,
            Salida {
                codigo: Some(0),
                stdout: b"hola\n".to_vec(),
                stderr: Vec::new(),
            }
        );
        // Un código distinto de cero es datos observables, no un fallo de la ejecución.
        let fallido = ejecutar("/usr/bin/false", &[], 4096).unwrap();
        assert_eq!(fallido.codigo, Some(1));
    }

    #[test]
    fn con_plazo_da_el_returncode_de_python_y_los_bytes() {
        let t = con_plazo(
            Command::new("/bin/sh").args(["-c", "printf '\\377'; echo e >&2; kill -9 $$"]),
            std::time::Duration::from_secs(10),
        )
        .unwrap()
        .unwrap();
        assert_eq!(t.codigo, -9, "muerto por señal: la señal en negativo");
        assert_eq!(t.stdout, vec![0xff], "sin decodificar");
        assert_eq!(t.stderr, b"e\n".to_vec());
        let agotado = con_plazo(
            Command::new("/bin/sleep").arg("5"),
            std::time::Duration::from_millis(100),
        )
        .unwrap();
        assert_eq!(agotado, None, "plazo agotado");
        let ausente = con_plazo(
            &mut Command::new("/no/existe/brida-prueba"),
            std::time::Duration::from_secs(1),
        );
        assert!(
            matches!(ausente, Err(Plazo::Lanzar(e)) if e.kind() == io::ErrorKind::NotFound),
            "no se pudo lanzar"
        );
    }

    #[test]
    fn falla_si_el_programa_no_existe_o_la_salida_excede() {
        let ausencia = ejecutar("/programa-que-no-existe-brida", &[], 4096);
        assert!(matches!(ausencia, Err(Error::Io { .. })));
        let grande = "x".repeat(200);
        let excedida = ejecutar("/bin/echo", &[&grande], 10);
        assert!(matches!(
            excedida,
            Err(Error::SalidaExcedida { limite: 10 })
        ));
    }

    /// Un lector que devuelve `Interrupted` las primeras veces y luego datos, como una
    /// lectura real interrumpida por señal.
    struct LecturaInterrumpida {
        dato: &'static [u8],
        leido: usize,
        interrupciones: usize,
    }

    impl Read for LecturaInterrumpida {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            if self.interrupciones > 0 {
                self.interrupciones -= 1;
                return Err(io::Error::from(io::ErrorKind::Interrupted));
            }
            let pendientes = self.dato.len() - self.leido;
            let n = pendientes.min(buf.len());
            buf[..n].copy_from_slice(&self.dato[self.leido..self.leido + n]);
            self.leido += n;
            Ok(n)
        }
    }

    #[test]
    fn la_lectura_reintenta_tras_un_interrupted() {
        let mut flujo = LecturaInterrumpida {
            dato: b"hola",
            leido: 0,
            interrupciones: 1,
        };
        let excedido = Arc::new(AtomicBool::new(false));
        let proceso = Arc::new(Mutex::new(None));
        let salida = leer_acotado(&mut flujo, 4096, &excedido, &proceso).unwrap();
        assert_eq!(salida, b"hola");
    }
}
