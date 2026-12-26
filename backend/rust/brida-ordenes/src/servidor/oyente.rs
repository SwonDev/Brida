//! `ServidorGestor`: el servidor HTTP del gestor. Atiende cada conexión en su hilo, con un plazo de
//! 10 s por cada lectura o escritura del cliente, y como mucho 64 a la vez: la siguiente recibe un
//! 503 hecho a mano y se cierra. Al apagar deja de aceptar y cierra el oyente sin esperar a las
//! conexiones abiertas (`server_close` con `block_on_close = False`).

use std::io::Write as _;
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::os::fd::AsRawFd as _;
use std::os::unix::net::UnixStream;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread::JoinHandle;
use std::time::Duration;

use super::gestor::Gestor;

/// `MAX_HILOS_HTTP`: las conexiones que se atienden a la vez.
const MAX_HILOS: usize = 64;
/// `request_queue_size`: la cola de conexiones pendientes del oyente.
const COLA: libc::c_int = 64;
/// `PLAZO_ESCRITURA_CLIENTE_S` (`Handler.timeout`): el plazo de cada operación con el cliente.
const PLAZO_CLIENTE: Duration = Duration::from_secs(10);
/// El plazo del 503 de saturación.
const PLAZO_SATURADO: Duration = Duration::from_secs(1);
/// El cuerpo del 503 de saturación.
const CUERPO_SATURADO: &[u8] = br#"{"error":{"message":"gestor ocupado; vuelve a intentarlo"}}"#;
/// Lo que se espera antes de volver a mirar el oyente tras un fallo que no es una interrupción:
/// con la conexión aún pendiente, el oyente sigue listo y sin espera el bucle gira sin descanso.
const PAUSA_FALLO: Duration = Duration::from_millis(20);

/// El oyente en marcha: su hilo acepta conexiones hasta que se cierra.
pub(super) struct Oyente {
    /// Al soltarlo, el hilo que acepta deja de hacerlo y suelta el oyente.
    despertador: UnixStream,
    hilo: JoinHandle<()>,
}

impl Oyente {
    /// Acepta conexiones en otro hilo y atiende cada una en el suyo con `atender`.
    pub(super) fn servir(
        oyente: TcpListener,
        gestor: Arc<Gestor>,
        atender: impl Fn(&TcpStream) + Send + Sync + 'static,
    ) -> std::io::Result<Self> {
        // SAFETY: vuelve a llamar a `listen` sobre un oyente válido y propio para fijar su cola.
        if unsafe { libc::listen(oyente.as_raw_fd(), COLA) } != 0 {
            return Err(std::io::Error::last_os_error());
        }
        let (despertador, aviso) = UnixStream::pair()?;
        let atender = Arc::new(atender);
        let hilo = std::thread::Builder::new()
            .name("oyente-gestor".into())
            .spawn(move || aceptar(&oyente, &aviso, &gestor, &atender))?;
        Ok(Self { despertador, hilo })
    }

    /// `server_close()`: deja de aceptar y cierra el oyente; las conexiones abiertas siguen.
    pub(super) fn cerrar(self) {
        drop(self.despertador);
        let _ = self.hilo.join();
    }
}

/// Una conexión en curso: al soltarse libera su sitio.
struct Cupo(Arc<AtomicUsize>);

impl Drop for Cupo {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

/// `serve_forever`: espera una conexión o el aviso de cierre, y atiende la conexión si queda sitio.
fn aceptar<F>(oyente: &TcpListener, aviso: &UnixStream, gestor: &Gestor, atender: &Arc<F>)
where
    F: Fn(&TcpStream) + Send + Sync + 'static,
{
    bucle(oyente, aviso, gestor, atender, TcpListener::accept);
}

/// El bucle de `serve_forever` con la forma de aceptar inyectable, para simular en las pruebas un
/// `accept` que falla.
fn bucle<F, A>(
    oyente: &TcpListener,
    aviso: &UnixStream,
    gestor: &Gestor,
    atender: &Arc<F>,
    mut aceptar_uno: A,
) where
    F: Fn(&TcpStream) + Send + Sync + 'static,
    A: FnMut(&TcpListener) -> std::io::Result<(TcpStream, SocketAddr)>,
{
    let activas = Arc::new(AtomicUsize::new(0));
    loop {
        let mut sondeos = [oyente.as_raw_fd(), aviso.as_raw_fd()].map(|fd| libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        });
        // SAFETY: dos `pollfd` válidos y propios; espera sin plazo a que uno esté listo.
        if unsafe { libc::poll(sondeos.as_mut_ptr(), 2, -1) } < 0 {
            if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
                std::thread::sleep(PAUSA_FALLO);
            }
            continue;
        }
        if sondeos[1].revents != 0 {
            return;
        }
        let (flujo, _) = match aceptar_uno(oyente) {
            Ok(aceptada) => aceptada,
            Err(error) => {
                if error.kind() != std::io::ErrorKind::Interrupted {
                    std::thread::sleep(PAUSA_FALLO);
                }
                continue;
            }
        };
        // Solo este hilo suma: entre leer y sumar, los demás solo pueden restar.
        if activas.load(Ordering::SeqCst) >= MAX_HILOS {
            saturado(&flujo, gestor);
            continue;
        }
        activas.fetch_add(1, Ordering::SeqCst);
        let cupo = Cupo(Arc::clone(&activas));
        let atender = Arc::clone(atender);
        // Si el hilo no nace, la conexión se cierra y su sitio se libera al soltar el cierre.
        let _ = std::thread::Builder::new().spawn(move || {
            let _cupo = cupo;
            let flujo = flujo;
            let _ = flujo.set_read_timeout(Some(PLAZO_CLIENTE));
            let _ = flujo.set_write_timeout(Some(PLAZO_CLIENTE));
            atender(&flujo);
        });
    }
}

/// No queda sitio: un 503 que pide reintentar en 1 s, y se cierra.
fn saturado(flujo: &TcpStream, gestor: &Gestor) {
    let _ = flujo.set_write_timeout(Some(PLAZO_SATURADO));
    let mut datos = format!(
        "HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json; charset=utf-8\r\n\
         Connection: close\r\nRetry-After: 1\r\nContent-Length: {}\r\n\r\n",
        CUERPO_SATURADO.len()
    )
    .into_bytes();
    datos.extend_from_slice(CUERPO_SATURADO);
    let mut escritor = flujo;
    if let Err(error) = escritor.write_all(&datos) {
        gestor.registrar_error_cierre("no se pudo enviar la respuesta de saturación", &error);
    }
    let _ = flujo.shutdown(Shutdown::Write);
}

#[cfg(test)]
mod pruebas {
    use std::io::{BufRead as _, BufReader, Read as _};

    use serde_json::json;

    use super::*;
    use crate::servidor::banco::Banco;

    #[test]
    fn un_fallo_al_aceptar_no_hace_girar_el_oyente() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let oyente = TcpListener::bind("127.0.0.1:0").expect("oyente");
        let direccion = oyente.local_addr().expect("dirección");
        let (despertador, aviso) = UnixStream::pair().expect("aviso");
        let _cliente = TcpStream::connect(direccion).expect("cliente");
        let llamadas = Arc::new(AtomicUsize::new(0));
        let cuenta = Arc::clone(&llamadas);
        let soltar = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(250));
            drop(despertador);
        });
        let mut aceptar_uno = move |_: &TcpListener| {
            cuenta.fetch_add(1, Ordering::SeqCst);
            Err(std::io::Error::from_raw_os_error(libc::EMFILE))
        };
        let atender = Arc::new(|_: &TcpStream| {});
        bucle(&oyente, &aviso, &banco.gestor, &atender, &mut aceptar_uno);
        soltar.join().expect("soltar");
        let total = llamadas.load(Ordering::SeqCst);
        assert!(total > 0, "el oyente ni intentó aceptar");
        assert!(total < 100, "giró en caliente: {total} intentos en 250 ms");
    }

    #[test]
    fn tras_un_fallo_temporal_el_oyente_sigue_atendiendo() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let gestor = Arc::clone(&banco.gestor);
        let oyente = TcpListener::bind("127.0.0.1:0").expect("oyente");
        let direccion = oyente.local_addr().expect("dirección");
        let (despertador, aviso) = UnixStream::pair().expect("aviso");
        let llamadas = Arc::new(AtomicUsize::new(0));
        let cuenta = Arc::clone(&llamadas);
        let atender = Arc::new(|flujo: &TcpStream| {
            let mut lector = BufReader::new(flujo);
            let mut linea = String::new();
            let _ = lector.read_line(&mut linea);
            let mut escritor = flujo;
            let _ = escritor
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}");
        });
        let hilo = std::thread::spawn(move || {
            let mut aceptar_uno = move |o: &TcpListener| {
                if cuenta.fetch_add(1, Ordering::SeqCst) < 3 {
                    return Err(std::io::Error::from_raw_os_error(libc::EMFILE));
                }
                o.accept()
            };
            bucle(&oyente, &aviso, &gestor, &atender, &mut aceptar_uno);
        });
        let mut cliente = TcpStream::connect(direccion).expect("conectar");
        cliente
            .write_all(b"GET /health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            .expect("petición");
        let mut respuesta = String::new();
        cliente.read_to_string(&mut respuesta).expect("respuesta");
        drop(despertador);
        hilo.join().expect("oyente");
        assert!(respuesta.starts_with("HTTP/1.1 200 OK"), "{respuesta}");
        assert_eq!(llamadas.load(Ordering::SeqCst), 4);
    }
}
