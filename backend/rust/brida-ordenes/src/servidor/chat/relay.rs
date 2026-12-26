//! `_relay`: la petición de chat va al backend y su respuesta vuelve al cliente tal cual, por trozos
//! (`Transfer-Encoding: chunked`), a medida que llega. Un vigía mira cada segundo si el cliente se
//! fue y, si ya hay respuesta del backend, corta su conexión. Si el backend falla antes de entregar
//! nada, se vuelve a asegurar y se repite la petición una vez; si mlx-serve la rechaza por memoria,
//! se pasa a su respaldo y también se repite. Un modelo con servidor dedicado va a su puerto, y si
//! este perdió el modelo (404) se reinicia y se repite. Con `stream`, mientras el backend procesa el
//! prompt sin entregar nada, el vigía manda además un latido cada 10 s.

use std::io::{BufRead, BufReader, Write as _};
use std::net::{Shutdown, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

use brida_nucleo::registro_uso::{self, Corte};
use brida_nucleo::{convivencia, json_py};
use regex::bytes::Regex;
use serde_json::{Value, json};

use super::asegurar_chat;
use super::registro::{self, Registro};
use super::vigia::{self, VUELTA};
use crate::servidor::activas::Alta;
use crate::servidor::asegurar::{Asegurado, anotar_corte, asegurar_respaldo};
use crate::servidor::dedicado::Dedicado;
use crate::servidor::gestor::{Fallo, Gestor};
use crate::servidor::http::{LINEA_MAXIMA, Peticion, Respuesta};
use crate::servidor::huella;
use crate::servidor::motivo;
use crate::servidor::proxy::{self, Cuerpo};
use crate::servidor::turno::Turno;

/// El `timeout` de `HTTPConnection` en el relay.
const PLAZO: Duration = Duration::from_mins(10);
/// Lo que `read1` pide cada vez.
const TROZO: usize = 8192;
/// Lo que se guarda del final de la respuesta para sus métricas.
const COLA: usize = 16384;
/// Cada cuánto se manda «procesando el prompt» mientras el backend no entrega nada.
const LATIDO_PREFILL: Duration = Duration::from_secs(10);

/// `_RE_TEXTO`: un trozo con texto o razonamiento, que marca el primer token (TTFT).
static RE_TEXTO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r#""(?:content|reasoning_content|reasoning)"\s*:\s*"[^"]"#).ok());

/// `RECHAZO_MEMORIA`: mlx-serve rechaza la petición porque no le cabe en la memoria disponible.
static RE_RECHAZO_MEMORIA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"(?i)requires ~?\d+ ?MB GPU memory|only ~?\d+ ?MB available").ok()
});

/// `MODELO_PERDIDO`: oMLX respondió 404 porque borró el modelo de su registro.
static RE_MODELO_PERDIDO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(?i)not found").ok());

/// Una petición de chat lista para el backend.
pub(super) struct Relay<'a> {
    pub(super) gestor: &'a Arc<Gestor>,
    pub(super) ident: &'a str,
    pub(super) crudo: &'a [u8],
    pub(super) peticion: &'a Peticion,
    /// La sesión de Trabajar que la manda.
    pub(super) sesion: Option<&'a str>,
    /// `streaming`: cuenta el TTFT y lleva el latido del prefill.
    pub(super) stream: bool,
    /// Su turno: mientras el modelo se vuelve a encender, no cuenta como una respuesta suya.
    pub(super) turno: Mutex<Turno<'a>>,
    /// El servidor dedicado del modelo: la petición va a su puerto y no al backend.
    pub(super) dedicado: Option<&'a Dedicado>,
    /// El servicio que `recuperar_compartido` reinicia si la respuesta dice que se perdió el
    /// modelo: el del servidor dedicado o, sin él, el `servicio` y el `puerto`.
    pub(super) recuperable: Option<&'a Dedicado>,
}

/// La cabecera del cliente: la del backend sin `Transfer-Encoding`, `Content-Length` ni
/// `Connection`, y en trozos.
fn comenzar(
    respuesta: &mut Respuesta<'_>,
    codigo: u16,
    del_backend: &[(String, String)],
) -> std::io::Result<()> {
    let mut cabeceras: Vec<(Vec<u8>, Vec<u8>)> = del_backend
        .iter()
        .filter(|(nombre, _)| {
            !["transfer-encoding", "content-length", "connection"]
                .iter()
                .any(|n| nombre.eq_ignore_ascii_case(n))
        })
        .map(|(nombre, valor)| (proxy::latin1(nombre), proxy::latin1(valor)))
        .collect();
    cabeceras.push((b"Transfer-Encoding".to_vec(), b"chunked".to_vec()));
    respuesta.comenzar(codigo, &cabeceras)
}

/// Lo que el bombeo comparte con su vigía: el cerrojo de las escrituras al cliente (el latido no
/// puede partir un trozo), lo reenviado hasta ahora, si la respuesta ya va en trozos, si el cliente
/// se fue y la conexión con el backend, para cortarla. Lleva también el id de la petición en
/// `ACTIVAS`.
struct Compartido {
    escritura: Mutex<()>,
    reenviado: AtomicUsize,
    id: String,
    /// `enmarcado_ref`: la cabecera ya salió y lo que sigue va en trozos.
    enmarcado: AtomicBool,
    /// `cliente_fuera`.
    fuera: AtomicBool,
    /// `vivo["conn"]`, desde que conecta.
    backend: Mutex<Option<TcpStream>>,
}

impl Compartido {
    /// `cortar_backend()`: marca que el cliente se fue y corta la conexión con el backend, si ya
    /// la hay, para que este cancele la tarea.
    fn cortar_backend(&self, gestor: &Gestor) {
        self.fuera.store(true, Ordering::SeqCst);
        let backend = self
            .backend
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(backend) = backend.as_ref()
            && let Err(error) = backend.shutdown(Shutdown::Both)
        {
            gestor
                .registrar_error_cierre("no se pudo interrumpir la conexión con el motor", &error);
        }
    }
}

/// La petición dada de alta en `ACTIVAS` mientras dura su relay (reintento incluido); al soltarse
/// se da de baja.
struct EnCurso<'g> {
    gestor: &'g Gestor,
    id: String,
}

impl Drop for EnCurso<'_> {
    fn drop(&mut self) {
        self.gestor.activas().baja(&self.id);
    }
}

/// Si la cabecera de la respuesta ya salió (`ya_cabecera`): entonces un error solo puede ir por el
/// stream.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Cabecera {
    Pendiente,
    Enviada,
}

/// Cómo acabó un intento.
enum Salida {
    /// La respuesta salió (o el cliente dejó de leerla): solo falta el cierre de los trozos.
    Hecho { enmarcado: bool },
    /// `HTTPError`: el backend respondió con un código que no es 2xx.
    Http { codigo: u16, detalle: String },
    /// Cualquier otra excepción, con lo que se llevaba reenviado.
    Error {
        motivo: String,
        reenviado: usize,
        enmarcado: bool,
    },
}

impl Relay<'_> {
    /// `_relay(crudo, streaming, ya_cabecera, reintento)`.
    pub(super) fn relay(
        &self,
        respuesta: &mut Respuesta<'_>,
        (cabecera, reintento): (Cabecera, bool),
    ) -> Result<(), Fallo> {
        let ya_cabecera = cabecera == Cabecera::Enviada;
        let cliente = respuesta
            .cliente()
            .try_clone()
            .map_err(|_| Fallo::NoPortado("un cliente que no se puede vigilar"))?;
        let en_curso = self.dar_de_alta()?;
        let compartido = Compartido {
            escritura: Mutex::new(()),
            reenviado: AtomicUsize::new(0),
            id: en_curso.id.clone(),
            enmarcado: AtomicBool::new(ya_cabecera),
            fuera: AtomicBool::new(false),
            backend: Mutex::new(None),
        };
        let salida = std::thread::scope(|hilos| {
            let (hecho, fin) = mpsc::channel::<()>();
            let (vigilado, vigia) = (&cliente, &compartido);
            hilos.spawn(move || vigilar(&fin, vigilado, self, vigia));
            let salida = self.bombear(respuesta, (cabecera, &compartido));
            drop(hecho);
            salida
        })?;
        let fuera = compartido.fuera.load(Ordering::SeqCst);
        let cerrar = |respuesta: &mut Respuesta<'_>, enmarcado: bool| {
            if enmarcado && !fuera {
                let _ = respuesta.escribir(b"0\r\n\r\n");
            }
        };
        match salida {
            Salida::Hecho { enmarcado } => cerrar(respuesta, enmarcado),
            Salida::Http { codigo, detalle } => {
                if registro_uso::agotada(&detalle) {
                    self.anotar_sin_memoria();
                }
                // El HTTPError llega antes de reenviar nada, así que reiniciar el servidor dedicado
                // que perdió el modelo (`recuperar_compartido`) o pasar al respaldo y repetir es
                // seguro.
                if reintento
                    && codigo == 404
                    && RE_MODELO_PERDIDO
                        .as_ref()
                        .is_some_and(|re| re.is_match(detalle.as_bytes()))
                    && let Some(servidor) = self.recuperable
                    && servidor.recuperar(self.gestor, self.ident, &detalle)?
                {
                    return self.relay(respuesta, (cabecera, false));
                }
                if reintento
                    && RE_RECHAZO_MEMORIA
                        .as_ref()
                        .is_some_and(|re| re.is_match(detalle.as_bytes()))
                    && self.pasar_a_respaldo(&detalle, cabecera, respuesta)?
                {
                    return self.relay(respuesta, (cabecera, false));
                }
                if ya_cabecera {
                    error_sse(respuesta, &format!("el motor devolvió {codigo}: {detalle}"));
                    cerrar(respuesta, true);
                } else {
                    let mensaje = format!("backend {codigo}: {detalle}");
                    json_error(respuesta, codigo, &mensaje);
                }
            }
            Salida::Error {
                motivo,
                reenviado,
                enmarcado,
            } => {
                if fuera {
                    let ident = self.ident;
                    self.gestor.log(&format!(
                        "{ident}: el cliente se fue; tarea cancelada en el backend"
                    ));
                    return Ok(());
                }
                let enmarcado = ya_cabecera || enmarcado;
                let cabecera = if enmarcado {
                    Cabecera::Enviada
                } else {
                    Cabecera::Pendiente
                };
                let mut sin_encender = None;
                if reintento && reenviado == 0 {
                    match self.recuperar_backend(&motivo, cabecera, respuesta)? {
                        Relanzado::Listo => return self.relay(respuesta, (cabecera, false)),
                        Relanzado::No => {}
                        Relanzado::Rechazado(motivo) => {
                            let gestor = self.gestor;
                            sin_encender =
                                Some(motivo::para_la_persona(gestor, self.ident, &motivo));
                        }
                    }
                }
                contestar_corte((&motivo, sin_encender), cabecera, respuesta);
            }
        }
        Ok(())
    }

    /// El motor se quedó sin memoria: se apunta con la configuración con la que cargó.
    fn anotar_sin_memoria(&self) {
        let cargas = convivencia::vivas(self.gestor.rutas());
        let configuracion = cargas
            .get(self.ident)
            .and_then(|carga| carga.get("configuracion"))
            .and_then(Value::as_object);
        anotar_corte(self.gestor, self.ident, Corte::SinMemoria, configuracion);
    }

    /// El intento: manda la petición, lee la respuesta y la reenvía.
    fn bombear(
        &self,
        respuesta: &mut Respuesta<'_>,
        (cabecera, compartido): (Cabecera, &Compartido),
    ) -> Result<Salida, Fallo> {
        let error = |motivo: String, reenviado, enmarcado| Salida::Error {
            motivo,
            reenviado,
            enmarcado,
        };
        let t0 = Instant::now();
        let flujo = match self.conectar_backend(compartido)? {
            Ok(flujo) => flujo,
            Err(motivo) => return Ok(error(motivo, 0, false)),
        };
        let mut lector = BufReader::new(flujo);
        let inicio = match proxy::leer_inicio(&mut lector).map_err(no_portado)? {
            Ok(inicio) => inicio,
            Err(motivo) => return Ok(error(motivo, 0, false)),
        };
        if inicio.codigo >= 400 {
            // `r.read()` dentro del `try`: si falla, es un error más del backend.
            let cuerpo =
                match proxy::leer_cuerpo(&mut lector, &inicio.cuerpo).map_err(no_portado)? {
                    Ok(cuerpo) => cuerpo,
                    Err(motivo) => return Ok(error(motivo, 0, false)),
                };
            let detalle: String = String::from_utf8_lossy(&cuerpo).chars().take(400).collect();
            return Ok(Salida::Http {
                codigo: inicio.codigo,
                detalle,
            });
        }
        if cabecera == Cabecera::Pendiente {
            if let Err(e) = comenzar(respuesta, inicio.codigo, &inicio.cabeceras) {
                return Ok(error(proxy::errno_py(&e), 0, false));
            }
            compartido.enmarcado.store(true, Ordering::SeqCst);
        }
        let mut lectura = Lectura::de(&inicio.cuerpo);
        let (mut reenviado, mut cola, mut primer) = (0, Vec::new(), None);
        loop {
            let trozo = match lectura.siguiente(&mut lector) {
                Ok(Some(trozo)) => trozo,
                Ok(None) => break,
                Err(motivo) => return Ok(error(motivo, reenviado, true)),
            };
            let escrito = {
                let _cerrojo = compartido
                    .escritura
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                respuesta.escribir(&marco(&trozo))
            };
            if escrito.is_err() {
                // El cliente se fue: no hay a quién responder, ni a quién cerrar los trozos.
                compartido.fuera.store(true, Ordering::SeqCst);
                return Ok(Salida::Hecho { enmarcado: true });
            }
            reenviado += trozo.len();
            compartido.reenviado.store(reenviado, Ordering::SeqCst);
            if primer.is_none() && RE_TEXTO.as_ref().is_some_and(|re| re.is_match(&trozo)) {
                let ahora = Instant::now();
                primer = Some(ahora);
                let ttft = ahora.duration_since(t0).as_secs_f64();
                self.gestor.activas().primer_texto(&compartido.id, ttft);
            }
            cola.extend_from_slice(&trozo);
            let sobra = cola.len().saturating_sub(COLA);
            cola.drain(..sobra);
            if self.gestor.activas().trozo(&compartido.id) {
                self.cancelada(respuesta, compartido);
                break;
            }
        }
        let datos = Registro {
            id: &compartido.id,
            ident: self.ident,
            stream: self.stream,
            t0,
            primer,
            cola: &cola,
        };
        registro::registrar_peticion(self.gestor, &datos);
        self.huella_tras_generar();
        Ok(Salida::Hecho { enmarcado: true })
    }

    /// `conectar_backend()`: conecta con el backend y deja la conexión a mano del vigía antes de
    /// mandar nada; si el cliente ya se fue, la corta. `Ok(Err(str(e)))` si no conecta o no envía.
    fn conectar_backend(
        &self,
        compartido: &Compartido,
    ) -> Result<Result<TcpStream, String>, Fallo> {
        let puerto = self.puerto();
        let flujo = match proxy::conectar(puerto, PLAZO) {
            Ok(flujo) => flujo,
            Err(motivo) => return Ok(Err(motivo)),
        };
        *compartido
            .backend
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = flujo.try_clone().ok();
        if compartido.fuera.load(Ordering::SeqCst) {
            compartido.cortar_backend(self.gestor);
            return Ok(Err(
                "el cliente cerró la conexión mientras arrancaba el motor".into(),
            ));
        }
        let autorizacion = self
            .peticion
            .cabecera("Authorization")
            .unwrap_or("Bearer local");
        // `self.path.partition("#")[0]`.
        let ruta = self
            .peticion
            .ruta
            .split_once('#')
            .map_or(self.peticion.ruta.as_str(), |(ruta, _)| ruta);
        Ok(proxy::pedir_json(&flujo, (puerto, ruta), self.crudo, autorizacion)?.map(|()| flujo))
    }

    /// `puerto_de_modelo(ident)`: el de su servidor dedicado, si lo tiene; si no, el del backend.
    fn puerto(&self) -> u16 {
        self.dedicado
            .map_or_else(|| self.gestor.puerto_backend(), Dedicado::puerto)
    }

    /// `capacidad` tras el relay, si el backend sirve este modelo: su huella, con el contexto y
    /// el motor del catálogo; con servidor dedicado, la del proceso que escucha en su puerto.
    /// Nunca corta la respuesta.
    fn huella_tras_generar(&self) {
        if let Some(dedicado) = self.dedicado {
            dedicado.huella_tras_generar(self.gestor, self.ident);
            return;
        }
        if self.gestor.modelo().as_deref() != Some(self.ident) {
            return;
        }
        match self.gestor.catalogo().get(self.ident) {
            Some(Value::Object(spec)) => huella::anotar(
                self.gestor,
                (self.ident, huella::Origen::Pid(self.gestor.pid())),
                (
                    spec.get("contexto"),
                    huella::motor_de(spec.get("motor_elegido"), spec.get("motor")),
                ),
                huella::Momento::Generacion,
            ),
            Some(valor) if json_py::verdadero(Some(valor)) => self.gestor.log(&format!(
                "memoria: no pude anotar la memoria de {} (AttributeError)",
                self.ident
            )),
            _ => {}
        }
    }

    /// `ACTIVAS[pid] = {…}`: la petición en curso, con un id nuevo, hasta que acabe su relay.
    fn dar_de_alta(&self) -> Result<EnCurso<'_>, Fallo> {
        let motor = match self.gestor.catalogo().get(self.ident) {
            Some(Value::Object(spec)) => spec.get("motor").cloned().unwrap_or(Value::Null),
            Some(valor) if json_py::verdadero(Some(valor)) => {
                return Err(Fallo::Lanza(
                    "AttributeError: la spec no es un objeto".into(),
                ));
            }
            _ => Value::Null,
        };
        let id = registro::id_peticion();
        self.gestor.activas().alta(&Alta {
            id: &id,
            modelo: self.ident,
            motor,
            sesion: self.sesion,
            stream: self.stream,
            bytes_peticion: self.crudo.len(),
        });
        Ok(EnCurso {
            gestor: self.gestor,
            id,
        })
    }

    /// La app pidió cortar la petición (`/abortar`): se anota y, por el stream, se avisa.
    fn cancelada(&self, respuesta: &Respuesta<'_>, compartido: &Compartido) {
        let (ident, id) = (self.ident, &compartido.id);
        self.gestor
            .log(&format!("{ident}: petición {id} cancelada desde la app"));
        let _cerrojo = compartido
            .escritura
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        error_sse(respuesta, "petición cancelada desde el gestor");
    }

    /// `_recuperar_backend(motivo, ya_cabecera)`: el backend se cortó sin responder nada; se
    /// vuelve a asegurar (con un latido cada 5 s si ya salió la cabecera). Si no se puede, dice por qué.
    fn recuperar_backend(
        &self,
        motivo: &str,
        cabecera: Cabecera,
        respuesta: &Respuesta<'_>,
    ) -> Result<Relanzado, Fallo> {
        let ident = self.ident;
        if ident.is_empty() {
            return Ok(Relanzado::No);
        }
        let corto: String = motivo.chars().take(100).collect();
        self.gestor.log(&format!(
            "{ident}: el backend se cortó sin haber respondido nada ({corto}); lo relanzo y reintento"
        ));
        let latido = format!(": relanzando {ident}\n\n");
        let relanzar = |gestor: &Gestor, ident: &str, turno: &mut Turno<'_>| {
            asegurar_chat(gestor, ident, self.dedicado, turno)
        };
        match self.asegurar_con_latidos(&relanzar, &latido, cabecera, respuesta)? {
            None => Ok(Relanzado::No),
            Some(Ok(())) => Ok(Relanzado::Listo),
            Some(Err(motivo)) => {
                self.gestor
                    .log(&format!("{ident}: no pude relanzarlo ({motivo})"));
                Ok(Relanzado::Rechazado(motivo))
            }
        }
    }

    /// `_pasar_a_respaldo`: mlx-serve rechazó por memoria y el modelo tiene respaldo; se sustituye
    /// por él y se repite la petición. Mientras cambia, con la cabecera enviada, va un comentario
    /// SSE cada 5 s.
    fn pasar_a_respaldo(
        &self,
        detalle: &str,
        cabecera: Cabecera,
        respuesta: &Respuesta<'_>,
    ) -> Result<bool, Fallo> {
        let ident = self.ident;
        let tiene_respaldo = match self.gestor.catalogo().get(ident) {
            Some(Value::Object(spec)) => json_py::verdadero(spec.get("respaldo")),
            _ => false,
        };
        // Un servidor dedicado no es el backend de la instancia: su etiqueta no es la de mlx-serve.
        if !tiene_respaldo || self.dedicado.is_some() || !self.gestor.etiqueta_empieza("mlx-serve")
        {
            return Ok(false);
        }
        let corto: String = detalle.chars().take(120).collect();
        self.gestor.log(&format!(
            "{ident}: mlx-serve rechaza por memoria ({corto}); paso al respaldo"
        ));
        let latido = format!(": cambiando {ident} a su respaldo\n\n");
        match self.asegurar_con_latidos(&asegurar_respaldo, &latido, cabecera, respuesta)? {
            None => Ok(false),
            Some(Ok(())) => Ok(true),
            Some(Err(motivo)) => {
                self.gestor.log(&format!(
                    "{ident}: el respaldo tampoco pudo arrancar ({motivo})"
                ));
                Ok(false)
            }
        }
    }

    /// Asegura el modelo en otro hilo con `asegurar_con` y, mientras, con la cabecera enviada, manda
    /// `latido` cada 5 s. `None` si el cliente dejó de leer los latidos.
    fn asegurar_con_latidos(
        &self,
        asegurar_con: &(dyn Fn(&Gestor, &str, &mut Turno<'_>) -> Asegurado + Sync),
        latido: &str,
        cabecera: Cabecera,
        respuesta: &Respuesta<'_>,
    ) -> Result<Option<Result<(), String>>, Fallo> {
        let ident = self.ident;
        let mut turno = self
            .turno
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        turno.deja_de_responder();
        let turno = &mut *turno;
        let (resultado, cortado) = std::thread::scope(|hilos| {
            let (listo, espera) = mpsc::channel();
            hilos.spawn(move || {
                let _ = listo.send(asegurar_con(self.gestor, ident, turno));
            });
            let mut cortado = false;
            loop {
                match espera.recv_timeout(Duration::from_secs(5)) {
                    Ok(resultado) => return (resultado, cortado),
                    Err(RecvTimeoutError::Timeout) => {
                        if cabecera == Cabecera::Enviada
                            && !cortado
                            && escribir_trozo(respuesta, latido.as_bytes()).is_err()
                        {
                            cortado = true;
                        }
                    }
                    Err(RecvTimeoutError::Disconnected) => {
                        return (Err(Fallo::Lanza("el motor no respondió".into())), cortado);
                    }
                }
            }
        });
        let resultado = resultado?;
        Ok((!cortado).then_some(resultado))
    }
}

/// El vigía de `_relay`: si el cliente se va, lo anota y corta la conexión con el backend, si ya
/// la hay, para que este cancele la tarea. Una petición que la app cortó con `/abortar` sigue
/// esperando su respuesta: entonces no se mira el cliente. En un stream, mientras la respuesta ya
/// va en trozos pero el backend no ha entregado nada, manda «procesando el prompt» cada 10 s.
fn vigilar(
    fin: &mpsc::Receiver<()>,
    cliente: &TcpStream,
    relay: &Relay<'_>,
    compartido: &Compartido,
) {
    let gestor = relay.gestor;
    let abortada = || gestor.activas().abortada(&compartido.id);
    let mut ultimo = Instant::now();
    while fin.recv_timeout(VUELTA) == Err(RecvTimeoutError::Timeout) {
        if abortada() {
            continue;
        }
        if vigia::se_fue(cliente) {
            if abortada() {
                continue;
            }
            return compartido.cortar_backend(gestor);
        }
        if relay.stream
            && compartido.enmarcado.load(Ordering::SeqCst)
            && compartido.reenviado.load(Ordering::SeqCst) == 0
            && ultimo.elapsed() >= LATIDO_PREFILL
        {
            let _cerrojo = compartido
                .escritura
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let mut flujo = cliente;
            let escrito = flujo
                .write_all(&marco(b": procesando el prompt\n\n"))
                .and_then(|()| flujo.flush());
            if escrito.is_err() {
                return compartido.cortar_backend(gestor);
            }
            ultimo = Instant::now();
        }
    }
}

/// La respuesta del backend como la lee `read1(8192)` de `http.client`.
enum Lectura {
    /// Por `Content-Length`: lo que falta.
    Largo(u64),
    HastaElCierre,
    /// `chunked`: lo que queda del trozo en curso (`None` antes del primero).
    Trozos(Option<u64>),
    Fin,
}

impl Lectura {
    const fn de(cuerpo: &Cuerpo) -> Self {
        match cuerpo {
            Cuerpo::Largo(largo) => Self::Largo(*largo),
            Cuerpo::HastaElCierre => Self::HastaElCierre,
            Cuerpo::Trozos => Self::Trozos(None),
        }
    }

    /// `read1(8192)`: lo siguiente, `None` al acabar o `Err(str(e))` si lanza.
    fn siguiente(&mut self, lector: &mut impl BufRead) -> Result<Option<Vec<u8>>, String> {
        let limite = match *self {
            Self::Fin | Self::Largo(0) => return Ok(None),
            Self::Largo(restante) => usize::try_from(restante).map_or(TROZO, |r| r.min(TROZO)),
            Self::HastaElCierre => TROZO,
            Self::Trozos(pendiente) => match self.trozo_pendiente(lector, pendiente)? {
                Some(restante) => usize::try_from(restante).map_or(TROZO, |r| r.min(TROZO)),
                None => return Ok(None),
            },
        };
        let datos = lector.fill_buf().map_err(|e| proxy::errno_py(&e))?;
        let tomado = datos[..datos.len().min(limite)].to_vec();
        lector.consume(tomado.len());
        let leidos = u64::try_from(tomado.len()).unwrap_or(u64::MAX);
        match self {
            Self::Largo(restante) => *restante = restante.saturating_sub(leidos),
            Self::Trozos(Some(restante)) => {
                if tomado.is_empty() {
                    return Err("IncompleteRead(0 bytes read)".into());
                }
                *restante = restante.saturating_sub(leidos);
            }
            _ => {}
        }
        if tomado.is_empty() {
            *self = Self::Fin;
            return Ok(None);
        }
        Ok(Some(tomado))
    }

    /// `_get_chunk_left()`: lo que queda del trozo en curso, leyendo el tamaño del siguiente si
    /// hace falta; `None` tras el último (y su remolque).
    fn trozo_pendiente(
        &mut self,
        lector: &mut impl BufRead,
        pendiente: Option<u64>,
    ) -> Result<Option<u64>, String> {
        if let Some(restante) = pendiente.filter(|r| *r > 0) {
            return Ok(Some(restante));
        }
        if pendiente.is_some() {
            let mut fin = [0; 2];
            let mut leidos = 0;
            while leidos < 2 {
                match lector.read(&mut fin[leidos..]) {
                    Ok(0) => {
                        return Err(format!(
                            "IncompleteRead({leidos} bytes read, {} more expected)",
                            2 - leidos
                        ));
                    }
                    Ok(n) => leidos += n,
                    Err(e) => return Err(proxy::errno_py(&e)),
                }
            }
        }
        let linea = crate::servidor::http::leer_linea(lector);
        if linea.len() > LINEA_MAXIMA {
            return Err("got more than 65536 bytes when reading chunk size".into());
        }
        let tamano = linea
            .split(|b| *b == b';')
            .next()
            .unwrap_or_default()
            .trim_ascii();
        let tamano = std::str::from_utf8(tamano)
            .ok()
            .filter(|t| !t.is_empty() && t.bytes().all(|b| b.is_ascii_hexdigit()))
            .and_then(|t| u64::from_str_radix(t, 16).ok())
            .ok_or_else(|| "IncompleteRead(0 bytes read)".to_owned())?;
        if tamano > 0 {
            *self = Self::Trozos(Some(tamano));
            return Ok(Some(tamano));
        }
        loop {
            let linea = crate::servidor::http::leer_linea(lector);
            if linea.len() > LINEA_MAXIMA {
                return Err("got more than 65536 bytes when reading trailer line".into());
            }
            if matches!(linea.as_slice(), b"\r\n" | b"\n" | b"") {
                break;
            }
        }
        *self = Self::Fin;
        Ok(None)
    }
}

/// Los datos como un trozo de `Transfer-Encoding: chunked`.
fn marco(datos: &[u8]) -> Vec<u8> {
    let mut marco = format!("{:X}\r\n", datos.len()).into_bytes();
    marco.extend_from_slice(datos);
    marco.extend_from_slice(b"\r\n");
    marco
}

/// Un trozo de la respuesta (`_chunk`).
pub(super) fn escribir_trozo(respuesta: &Respuesta<'_>, datos: &[u8]) -> std::io::Result<()> {
    respuesta.escribir(&marco(datos))
}

/// El final de un backend que se cortó: por qué no se pudo volver a encender o, si no se intentó, el error de la conexión.
fn contestar_corte(
    (motivo, sin_encender): (&str, Option<String>),
    cabecera: Cabecera,
    respuesta: &mut Respuesta<'_>,
) {
    if matches!(cabecera, Cabecera::Enviada) {
        let mensaje =
            sin_encender.unwrap_or_else(|| format!("error al hablar con el motor: {motivo}"));
        error_sse(respuesta, &mensaje);
        let _ = respuesta.escribir(b"0\r\n\r\n");
    } else if let Some(mensaje) = sin_encender {
        json_error(respuesta, 503, &mensaje);
    } else {
        json_error(respuesta, 502, motivo);
    }
}

/// Cómo acaba [`Relay::recuperar_backend`].
enum Relanzado {
    Listo,
    /// El cliente se fue o no se sabe qué modelo era.
    No,
    /// No se pudo encender, con su motivo.
    Rechazado(String),
}

/// `_error_sse(mensaje)`: un error que solo puede ir por el stream.
pub(super) fn error_sse(respuesta: &Respuesta<'_>, mensaje: &str) {
    let marco = json!({"error": {"message": mensaje, "type": "servidor_mcode"}});
    let texto = format!("data: {}\n\ndata: [DONE]\n\n", super::volcar(&marco));
    let _ = escribir_trozo(respuesta, texto.as_bytes());
}

/// `_json({"error": {"message": mensaje}}, codigo)`.
fn json_error(respuesta: &mut Respuesta<'_>, codigo: u16, mensaje: &str) {
    let cuerpo = json!({"error": {"message": mensaje}});
    respuesta.json(codigo, super::volcar(&cuerpo).as_bytes());
}

/// Lo que `http.client` lanza y el relay no reproduce responde un 502 (o cierra si ya salió la
/// cabecera).
fn no_portado(fallo: Fallo) -> Fallo {
    match fallo {
        Fallo::Lanza(_) => Fallo::NoPortado("una respuesta del backend que http.client rechaza"),
        otro @ Fallo::NoPortado(_) => otro,
    }
}
