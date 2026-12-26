//! La única puerta de una tarea hacia fuera: un proxy HTTP que pregunta por cada dominio, y el camino hasta el modelo.
//!
//! Atiende tres cosas en el mismo puerto: `CONNECT dominio:puerto` (todo lo cifrado), `GET http://…` y, sin dominio, las
//! rutas del gestor que sirven para conversar. El resto del gestor (apagar modelos, cancelar respuestas) no se alcanza.
//!
//! Antes que nada mira la clave de la tarea: al puerto llega cualquier programa del Mac, y sin ella no se le atiende.

use std::fs::OpenOptions;
use std::io::{self, Read as _, Write as _};
use std::net::{Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::Duration;

use crate::canal::{self, Puerta};
use crate::cuenta::Cuenta;
use crate::cuidador::Reponer;
use crate::destino::Destino;
use crate::permisos::{Permisos, Resultado};
use crate::secreto::Secreto;
use crate::textos;

/// Lo que ocupa como mucho la cabecera de una petición.
const TOPE_CABECERA: usize = 64 * 1024;
/// Lo que se espera a que llegue entera.
const PLAZO_CABECERA: Duration = Duration::from_secs(15);
/// Lo que se espera a cada dirección de un servidor.
const PLAZO_CONEXION: Duration = Duration::from_secs(15);
/// Lo que ocupan como mucho los motivos apuntados.
const TOPE_MOTIVOS: u64 = 1024 * 1024;
/// Conexiones a la vez: de sobra para instalar dependencias, y un tope para un programa que las abre sin fin.
const TOPE_CONEXIONES: usize = 256;
/// Cabeceras que son de cada tramo y no se pasan al siguiente.
const DE_TRAMO: [&str; 6] = [
    "connection",
    "proxy-connection",
    "proxy-authorization",
    "proxy-authenticate",
    "keep-alive",
    "host",
];
/// Por donde va la conversación de OMP con el modelo, y lo más que ocupa una que se lea entera.
const CONVERSAR: &str = "/v1/chat/completions";
const TOPE_CONVERSACION: u64 = 64 * 1024 * 1024;
/// Lo que una tarea puede pedir al gestor.
const RUTAS_DEL_MODELO: [(&str, &str); 7] = [
    ("GET", "/health"),
    ("GET", "/v1/models"),
    ("POST", CONVERSAR),
    ("POST", "/v1/completions"),
    ("POST", "/v1/responses"),
    ("POST", "/v1/messages"),
    ("POST", "/v1/messages/count_tokens"),
];

/// Cómo se llega a un destino ya permitido.
type Salida = fn(&Destino) -> io::Result<TcpStream>;

/// Con quién habla el paso.
#[derive(Debug, Clone)]
pub(crate) struct Paso {
    /// La clave de esta tarea.
    pub(crate) secreto: Secreto,
    pub(crate) permisos: Permisos,
    /// El puerto del gestor de modelos.
    pub(crate) gestor: u16,
    /// Lo que se hace si deja de contestar.
    pub(crate) reponer: Option<Reponer>,
    pub(crate) idioma: &'static str,
    /// [`salir`], salvo en las pruebas.
    pub(crate) salida: Salida,
    /// Donde se apunta por qué no se ha dejado salir, para las herramientas que se lo callan.
    pub(crate) motivos: PathBuf,
    /// Lo que pide al modelo.
    pub(crate) cuenta: Arc<Cuenta>,
    /// Donde el agente habla con Brida.
    pub(crate) puerta: Arc<Puerta>,
}

/// Se conecta con un destino de internet; nunca con este Mac ni con la red de la persona.
pub(crate) fn salir(destino: &Destino) -> io::Result<TcpStream> {
    conectar(&destino.direcciones()?)
}

/// Por qué no se atiende una petición.
struct Rechazo {
    codigo: u16,
    motivo: String,
}

/// Una petición ya leída: su primera línea, sus cabeceras y lo que haya llegado del cuerpo.
struct Peticion {
    metodo: String,
    objetivo: String,
    cabeceras: Vec<(String, String)>,
    resto: Vec<u8>,
}

/// Atiende conexiones hasta que acabe el proceso.
pub(crate) fn abrir(oyente: TcpListener, paso: Paso) {
    let paso = Arc::new(paso);
    let abiertas = Arc::new(AtomicUsize::new(0));
    thread::spawn(move || {
        for conexion in oyente.incoming() {
            let Ok(cliente) = conexion else {
                // Sin descriptores libres `accept` falla al momento: se espera a que se cierre alguna.
                thread::sleep(Duration::from_millis(50));
                continue;
            };
            if abiertas.fetch_add(1, Ordering::AcqRel) >= TOPE_CONEXIONES {
                abiertas.fetch_sub(1, Ordering::AcqRel);
                continue;
            }
            let paso = Arc::clone(&paso);
            let cuenta = Arc::clone(&abiertas);
            thread::spawn(move || {
                // Que un cliente corte a medias es lo normal y no hay a quién contárselo.
                let _ = paso.atender(cliente);
                cuenta.fetch_sub(1, Ordering::AcqRel);
            });
        }
    });
}

/// Atiende solo lo que el agente le dice a Brida, hasta que acabe el proceso. Por aquí no se llega a ningún modelo ni a internet.
///
/// Los programas que la usan mandan la clave en una cabecera: así no queda en una dirección que ellos puedan apuntar.
pub(crate) fn abrir_puerta(
    oyente: TcpListener,
    puerta: Arc<Puerta>,
    secreto: Secreto,
    idioma: &'static str,
) {
    let abiertas = Arc::new(AtomicUsize::new(0));
    thread::spawn(move || {
        for conexion in oyente.incoming() {
            let Ok(mut cliente) = conexion else {
                thread::sleep(Duration::from_millis(50));
                continue;
            };
            if abiertas.fetch_add(1, Ordering::AcqRel) >= TOPE_CONEXIONES {
                abiertas.fetch_sub(1, Ordering::AcqRel);
                continue;
            }
            let (puerta, cuenta) = (Arc::clone(&puerta), Arc::clone(&abiertas));
            let secreto = secreto.clone();
            thread::spawn(move || {
                let _ = cliente.set_read_timeout(Some(PLAZO_CABECERA));
                let _ = match Peticion::leer(&mut cliente) {
                    Ok(Some(peticion))
                        if !peticion
                            .cabecera("authorization")
                            .is_some_and(|c| secreto.autoriza(c)) =>
                    {
                        responder(&mut cliente, &sin_clave(403, idioma))
                    }
                    Ok(Some(peticion)) if peticion.objetivo == canal::RUTA => {
                        hablar(cliente, peticion, &puerta, idioma)
                    }
                    Ok(_) => responder(&mut cliente, &invalida(idioma)),
                    Err(causa) => Err(causa),
                };
                cuenta.fetch_sub(1, Ordering::AcqRel);
            });
        }
    });
}

impl Paso {
    fn atender(&self, mut cliente: TcpStream) -> io::Result<()> {
        cliente.set_read_timeout(Some(PLAZO_CABECERA))?;
        let Some(mut peticion) = Peticion::leer(&mut cliente)? else {
            return responder(&mut cliente, &self.invalida());
        };
        if let Err(rechazo) = self.reconocer(&mut peticion) {
            return responder(&mut cliente, &rechazo);
        }
        if peticion.objetivo == canal::RUTA {
            return hablar(cliente, peticion, &self.puerta, self.idioma);
        }
        if peticion.metodo == "POST"
            && self.puerta.por_cerrar()
            && let Some((tipo, cuerpo)) = self.cerrar_turno(&mut cliente, &mut peticion)?
        {
            return contestar(&mut cliente, "200 OK", tipo, &cuerpo);
        }
        cliente.set_read_timeout(None)?;
        let cifrada = peticion.metodo == "CONNECT";
        // Al gestor pasa una petición y nada más: detrás de una permitida no puede ir otra que no lo está.
        let mut cuerpo = None;
        let mut en_curso = None;
        let servidor = if peticion.objetivo.starts_with('/') {
            let Some(largo) = peticion.largo_del_cuerpo() else {
                return responder(&mut cliente, &self.invalida());
            };
            peticion
                .resto
                .truncate(usize::try_from(largo).unwrap_or(usize::MAX));
            cuerpo = Some(largo.saturating_sub(peticion.resto.len().try_into().unwrap_or(largo)));
            if peticion.metodo == "POST" {
                en_curso = Some(self.cuenta.pide(largo));
            }
            self.hacia_el_modelo(&peticion)
        } else {
            self.hacia_internet(&peticion)
        };
        let mut servidor = match servidor {
            Ok(servidor) => servidor,
            Err(rechazo) => {
                self.apuntar(&rechazo);
                return responder(&mut cliente, &rechazo);
            }
        };
        if cifrada {
            cliente.write_all(b"HTTP/1.1 200 Connection established\r\n\r\n")?;
        }
        servidor.write_all(&peticion.resto)?;
        match cuerpo {
            None => unir(cliente, servidor, None, |c| c),
            Some(_) => unir(cliente, servidor, cuerpo, |c| self.cuenta.escuchar(c)),
        }?;
        drop(en_curso);
        Ok(())
    }

    /// Mira que traiga la clave de la tarea, y se la quita: de aquí no pasa.
    ///
    /// Lo que va a este Mac la lleva en la ruta, y lo que va a internet, como la de cualquier proxy. Ahí, a quien no trae ninguna se le
    /// dice cómo se da: git, entre otros, no la manda hasta que se la piden.
    fn reconocer(&self, peticion: &mut Peticion) -> Result<(), Rechazo> {
        if peticion.objetivo.starts_with('/') {
            let ruta = self.secreto.tras_la_clave(&peticion.objetivo);
            let ruta = ruta.ok_or_else(|| sin_clave(403, self.idioma))?.to_owned();
            peticion.objetivo = ruta;
            return Ok(());
        }
        match peticion.cabecera("proxy-authorization") {
            Some(dicha) if self.secreto.autoriza_al_proxy(dicha) => Ok(()),
            Some(_) => Err(sin_clave(403, self.idioma)),
            None => Err(sin_clave(407, self.idioma)),
        }
    }

    /// Abre la conexión con un sitio de internet, si la persona lo permite, y le manda la cabecera.
    fn hacia_internet(&self, peticion: &Peticion) -> Result<TcpStream, Rechazo> {
        let (destino, ruta) = if peticion.metodo == "CONNECT" {
            (peticion.objetivo.parse::<Destino>(), None)
        } else {
            let (servidor, ruta) = partir_url(&peticion.objetivo).ok_or_else(|| self.invalida())?;
            let destino = if servidor.ends_with(']') || !servidor.contains(':') {
                Destino::nuevo(servidor, 80)
            } else {
                servidor.parse()
            };
            (destino, Some(ruta))
        };
        let destino = destino.map_err(|_| self.invalida())?;
        match self.permisos.pedir(&destino) {
            Ok(Resultado::Permitido) => {}
            Ok(no) => {
                return Err(Rechazo::nuevo(
                    403,
                    textos::sin_permiso(no, &destino, self.idioma),
                ));
            }
            Err(causa) => {
                // Sin poder leer los permisos no se sale, y no es culpa del sitio.
                let causa = io::Error::other(causa.to_string());
                return Err(self.sin_conexion("Brida", &causa));
            }
        }
        // Solo se pregunta al servidor de nombres con el permiso ya dado: una consulta también saca información.
        let mut servidor = (self.salida)(&destino).map_err(|causa| {
            if causa.kind() == io::ErrorKind::PermissionDenied {
                let valores = [("destino", &*destino.to_string())];
                Rechazo::nuevo(403, textos::DESTINO_LOCAL.en(self.idioma, &valores))
            } else {
                self.sin_conexion(&destino.to_string(), &causa)
            }
        })?;
        if let Some(ruta) = ruta {
            servidor
                .write_all(&peticion.reescrita(&ruta, &destino.anfitrion()))
                .map_err(|causa| self.sin_conexion(&destino.to_string(), &causa))?;
        }
        Ok(servidor)
    }

    /// Si el agente acaba de decir que ha acabado o de preguntar algo, lo que cierra su turno. La petición queda leída entera, para
    /// poder pasarla al modelo si no era esa.
    fn cerrar_turno(
        &self,
        cliente: &mut TcpStream,
        peticion: &mut Peticion,
    ) -> io::Result<Option<(&'static str, String)>> {
        let suya = peticion.objetivo == CONVERSAR && peticion.de_casa();
        let largo = peticion
            .largo_del_cuerpo()
            .filter(|l| *l <= TOPE_CONVERSACION);
        let Some(largo) = largo.filter(|_| suya) else {
            return Ok(None);
        };
        let tiene = u64::try_from(peticion.resto.len()).unwrap_or(largo);
        cliente
            .take(largo.saturating_sub(tiene))
            .read_to_end(&mut peticion.resto)?;
        let cuerpo = usize::try_from(largo).unwrap_or(usize::MAX);
        let cuerpo = &peticion.resto[..cuerpo.min(peticion.resto.len())];
        Ok(self.puerta.cerrar_turno(cuerpo))
    }

    /// Abre la conexión con el gestor y le manda la cabecera.
    fn hacia_el_modelo(&self, peticion: &Peticion) -> Result<TcpStream, Rechazo> {
        let ruta = peticion.objetivo.split(['?', '#']).next().unwrap_or("");
        if !peticion.de_casa()
            || !RUTAS_DEL_MODELO
                .iter()
                .any(|&(metodo, admitida)| metodo == peticion.metodo && admitida == ruta)
        {
            return Err(Rechazo::nuevo(
                403,
                textos::RUTA_DEL_GESTOR.en(self.idioma, &[]),
            ));
        }
        let pedir = |puerto: u16| {
            let gestor = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
            let mut servidor = conectar(&[gestor])?;
            servidor.write_all(&peticion.reescrita(&peticion.objetivo, &gestor.to_string()))?;
            Ok(servidor)
        };
        pedir(self.gestor)
            .or_else(|causa| {
                // Lo comparten todas las tareas y con Brida cerrada no lo repone nadie más.
                match self.reponer.as_ref().and_then(|Reponer(poner)| poner()) {
                    Some(puerto) => pedir(puerto),
                    None => Err(causa),
                }
            })
            .map_err(|causa| self.sin_conexion("Brida", &causa))
    }

    /// Sin apuntarlo solo se pierde la explicación.
    fn apuntar(&self, rechazo: &Rechazo) {
        let archivo = OpenOptions::new().append(true).open(&self.motivos);
        if let Ok(mut archivo) = archivo
            && archivo.metadata().is_ok_and(|m| m.len() < TOPE_MOTIVOS)
        {
            let _ = archivo.write_all(format!("Brida: {}\n", rechazo.motivo).as_bytes());
        }
    }

    fn invalida(&self) -> Rechazo {
        invalida(self.idioma)
    }

    fn sin_conexion(&self, con: &str, causa: &io::Error) -> Rechazo {
        let valores = [
            ("destino", con),
            ("causa", &*textos::causa(causa, self.idioma)),
        ];
        Rechazo::nuevo(502, textos::SIN_CONEXION.en(self.idioma, &valores))
    }
}

/// Un mensaje del agente a Brida. No es una petición al modelo y no cuenta como tal: por ellas se sabe si el encargo le llegó.
fn hablar(
    mut cliente: TcpStream,
    mut peticion: Peticion,
    puerta: &Puerta,
    idioma: &str,
) -> io::Result<()> {
    if !peticion.de_casa() {
        let motivo = textos::RUTA_DEL_GESTOR.en(idioma, &[]);
        return responder(&mut cliente, &Rechazo::nuevo(403, motivo));
    }
    let largo = peticion.largo_del_cuerpo().filter(|l| *l <= canal::TOPE);
    let Some(largo) = largo else {
        return responder(&mut cliente, &invalida(idioma));
    };
    // No hay nada que Brida le cuente sin que pregunte.
    if peticion.metodo != "POST" {
        return contestar(&mut cliente, "405 Method Not Allowed", JSON, "");
    }
    let mut cuerpo = std::mem::take(&mut peticion.resto);
    let falta = largo.saturating_sub(cuerpo.len().try_into().unwrap_or(largo));
    (&mut cliente).take(falta).read_to_end(&mut cuerpo)?;
    cuerpo.truncate(usize::try_from(largo).unwrap_or(usize::MAX));
    match puerta.atender(&cuerpo) {
        Some(respuesta) => contestar(&mut cliente, "200 OK", JSON, &respuesta.to_string()),
        None => contestar(&mut cliente, "202 Accepted", JSON, ""),
    }
}

fn sin_clave(codigo: u16, idioma: &str) -> Rechazo {
    Rechazo::nuevo(codigo, textos::SIN_CLAVE.en(idioma, &[]))
}

fn invalida(idioma: &str) -> Rechazo {
    Rechazo::nuevo(400, textos::PETICION_INVALIDA.en(idioma, &[]))
}

impl Rechazo {
    fn nuevo(codigo: u16, motivo: String) -> Self {
        Self { codigo, motivo }
    }
}

impl Peticion {
    /// Lee la cabecera. `None` si no es HTTP/1, si es enorme o si trae algo ambiguo.
    fn leer(cliente: &mut TcpStream) -> io::Result<Option<Self>> {
        let mut leido = Vec::with_capacity(1024);
        let mut trozo = [0_u8; 4096];
        let fin = loop {
            if let Some(fin) = leido.windows(4).position(|v| v == b"\r\n\r\n") {
                break fin;
            }
            if leido.len() >= TOPE_CABECERA {
                return Ok(None);
            }
            let n = cliente.read(&mut trozo)?;
            if n == 0 {
                return Ok(None);
            }
            leido.extend_from_slice(&trozo[..n]);
        };
        let resto = leido.split_off(fin + 4);
        leido.truncate(fin);
        Ok(String::from_utf8(leido)
            .ok()
            .and_then(|cabecera| Self::interpretar(&cabecera, resto)))
    }

    fn interpretar(cabecera: &str, resto: Vec<u8>) -> Option<Self> {
        let mut lineas = cabecera.split("\r\n");
        let mut primera = lineas.next()?.split(' ');
        let (metodo, objetivo, version) = (primera.next()?, primera.next()?, primera.next()?);
        if primera.next().is_some()
            || !matches!(version, "HTTP/1.0" | "HTTP/1.1")
            // Un salto de línea suelto o un tabulador parten la línea para otros programas, y verían otra petición.
            || !objetivo.bytes().all(|b| b.is_ascii_graphic())
            || metodo.is_empty()
            || !metodo.bytes().all(|b| b.is_ascii_uppercase())
        {
            return None;
        }
        let cabeceras = lineas
            .map(|linea| {
                let (nombre, valor) = linea.split_once(':')?;
                let valido = !nombre.is_empty()
                    && nombre
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&b))
                    && !valor.contains(|c: char| c.is_control() && c != '\t');
                valido.then(|| (nombre.to_owned(), valor.trim().to_owned()))
            })
            .collect::<Option<Vec<_>>>()?;
        Some(Self {
            metodo: metodo.to_owned(),
            objetivo: objetivo.to_owned(),
            cabeceras,
            resto,
        })
    }

    fn cabecera(&self, nombre: &str) -> Option<&str> {
        self.cabeceras
            .iter()
            .find(|(n, _)| n.eq_ignore_ascii_case(nombre))
            .map(|(_, valor)| valor.as_str())
    }

    /// ¿La hace un programa de esta tarea? Una página web abierta en el navegador también puede llamar a este puerto: trae `Origin`
    /// o el nombre de su web.
    fn de_casa(&self) -> bool {
        self.cabecera("host").is_some_and(|h| {
            let nombre = h.rsplit_once(':').map_or(h, |(nombre, _)| nombre);
            matches!(nombre, "127.0.0.1" | "localhost")
        }) && self.cabecera("origin").is_none()
    }

    /// Lo que ocupa el cuerpo. `None` si se puede entender de dos maneras.
    fn largo_del_cuerpo(&self) -> Option<u64> {
        if self.cabecera("transfer-encoding").is_some() {
            return None;
        }
        let mut largos = self
            .cabeceras
            .iter()
            .filter(|(nombre, _)| nombre.eq_ignore_ascii_case("content-length"))
            .map(|(_, valor)| valor);
        let Some(largo) = largos.next() else {
            return Some(0);
        };
        let solo_cifras = !largo.is_empty() && largo.bytes().all(|b| b.is_ascii_digit());
        if largos.next().is_some() || !solo_cifras {
            return None;
        }
        largo.parse().ok()
    }

    /// La cabecera para el siguiente tramo, con una sola petición por conexión: la siguiente vuelve a pasar por el permiso.
    fn reescrita(&self, ruta: &str, anfitrion: &str) -> Vec<u8> {
        use std::fmt::Write as _;
        let mut texto = format!("{} {ruta} HTTP/1.1\r\nHost: {anfitrion}\r\n", self.metodo);
        for (nombre, valor) in &self.cabeceras {
            if !DE_TRAMO.iter().any(|d| nombre.eq_ignore_ascii_case(d)) {
                let _ = write!(texto, "{nombre}: {valor}\r\n");
            }
        }
        texto.push_str("Connection: close\r\n\r\n");
        texto.into_bytes()
    }
}

/// El servidor y la ruta de una dirección `http://`. Con usuario o contraseña dentro no se admite.
fn partir_url(url: &str) -> Option<(&str, String)> {
    let prefijo = url.get(..7)?;
    if !prefijo.eq_ignore_ascii_case("http://") {
        return None;
    }
    let resto = &url[7..];
    let corte = resto.find(['/', '?', '#']).unwrap_or(resto.len());
    let (servidor, ruta) = resto.split_at(corte);
    let ruta = ruta.split('#').next().unwrap_or("");
    let ruta = if ruta.starts_with('/') {
        ruta.to_owned()
    } else {
        format!("/{ruta}")
    };
    (!servidor.contains('@')).then_some((servidor, ruta))
}

fn conectar(direcciones: &[SocketAddr]) -> io::Result<TcpStream> {
    let mut ultimo = io::Error::from(io::ErrorKind::AddrNotAvailable);
    for direccion in direcciones {
        match TcpStream::connect_timeout(direccion, PLAZO_CONEXION) {
            Ok(servidor) => {
                servidor.set_nodelay(true)?;
                return Ok(servidor);
            }
            Err(causa) => ultimo = causa,
        }
    }
    Err(ultimo)
}

/// Pasa los bytes en los dos sentidos hasta que acaben los dos. Con `tope`, del cliente solo pasan esos: si manda más, se corta.
/// Lo que contesta el servidor pasa por `salida`.
fn unir<W: io::Write>(
    cliente: TcpStream,
    servidor: TcpStream,
    tope: Option<u64>,
    salida: impl FnOnce(TcpStream) -> W,
) -> io::Result<()> {
    cliente.set_nodelay(true)?;
    let (mut de_cliente, mut a_servidor) = (cliente.try_clone()?, servidor.try_clone()?);
    let subida = thread::spawn(move || {
        let mut cierre = Shutdown::Write;
        if let Some(tope) = tope {
            let _ = io::copy(&mut (&de_cliente).take(tope), &mut a_servidor);
            // Se sigue mirando: si el cliente cuelga, el gestor tiene que enterarse para dejar de generar.
            if de_cliente.read(&mut [0]).is_ok_and(|n| n > 0) {
                cierre = Shutdown::Both;
            }
        } else {
            let _ = io::copy(&mut de_cliente, &mut a_servidor);
        }
        let _ = a_servidor.shutdown(cierre);
    });
    let (mut de_servidor, a_cliente) = (servidor, cliente);
    let bajada = io::copy(&mut de_servidor, &mut salida(a_cliente.try_clone()?));
    // Sin servidor no hay a quién mandar más: se cierra todo para que el otro sentido también acabe.
    let _ = a_cliente.shutdown(Shutdown::Both);
    let _ = de_servidor.shutdown(Shutdown::Both);
    let _ = subida.join();
    bajada.map(drop)
}

const JSON: &str = "application/json";

/// Contesta con ese cuerpo, o con nada.
fn contestar(cliente: &mut TcpStream, estado: &str, tipo: &str, cuerpo: &str) -> io::Result<()> {
    let respuesta = format!(
        "HTTP/1.1 {estado}\r\nContent-Type: {tipo}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{cuerpo}",
        cuerpo.len()
    );
    cliente.write_all(respuesta.as_bytes())?;
    cliente.shutdown(Shutdown::Write)
}

/// Contesta por qué no se atiende: en la primera línea, que es lo que enseñan casi todas las herramientas, y en el cuerpo.
fn responder(cliente: &mut TcpStream, rechazo: &Rechazo) -> io::Result<()> {
    let resumen = match rechazo.codigo {
        400 => "Bad Request",
        403 => "Blocked by Brida",
        407 => "Proxy Authentication Required",
        _ => "Bad Gateway",
    };
    let como = if rechazo.codigo == 407 {
        "Proxy-Authenticate: Basic realm=\"Brida\"\r\n"
    } else {
        ""
    };
    let respuesta = format!(
        "HTTP/1.1 {} {resumen}\r\n{como}Content-Type: text/plain; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}\n",
        rechazo.codigo,
        rechazo.motivo.len() + 1,
        rechazo.motivo
    );
    cliente.write_all(respuesta.as_bytes())?;
    cliente.shutdown(Shutdown::Write)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permisos::{Ambito, Respuesta};
    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD;
    use std::path::Path;
    use std::sync::mpsc;

    /// Un paso con sus permisos en una carpeta propia, que se borra al acabar.
    struct Prueba {
        carpeta: PathBuf,
        puerto: u16,
        secreto: Secreto,
        permisos: Permisos,
        cuenta: Arc<Cuenta>,
    }

    impl Prueba {
        fn nueva(nombre: &str, salida: Salida, gestor: u16) -> Self {
            Self::que_repone(nombre, salida, gestor, None)
        }

        fn que_repone(nombre: &str, salida: Salida, gestor: u16, reponer: Option<Reponer>) -> Self {
            let carpeta =
                std::env::temp_dir().join(format!("brida-paso-{}-{nombre}", std::process::id()));
            let permisos = Permisos::nuevos(carpeta.join("t.json"), carpeta.join("p.json"))
                .con_plazo(Duration::from_millis(300));
            let oyente = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("paso");
            let puerto = oyente.local_addr().expect("puerto").port();
            let cuenta = Arc::<Cuenta>::default();
            let secreto = Secreto::nuevo().expect("azar");
            let paso = Paso {
                secreto: secreto.clone(),
                permisos: permisos.clone(),
                gestor,
                reponer,
                idioma: "es",
                salida,
                motivos: carpeta.join("motivos"),
                cuenta: Arc::clone(&cuenta),
                puerta: Arc::new(Puerta::nueva(carpeta.clone(), "es")),
            };
            abrir(oyente, paso);
            Self {
                carpeta,
                puerto,
                secreto,
                permisos,
                cuenta,
            }
        }

        fn permitir(&self, destino: &str) {
            self.permisos
                .responder(
                    &destino.parse().expect(destino),
                    Respuesta::Permitir,
                    Ambito::Tarea,
                )
                .expect("permitir");
        }

        /// Lo pide el programa de la tarea, con su clave.
        fn pide(&self, texto: &str) -> String {
            self.pide_tal_cual(&con_clave(texto, &self.secreto))
        }

        fn pide_tal_cual(&self, texto: &str) -> String {
            let mut conexion =
                TcpStream::connect((Ipv4Addr::LOCALHOST, self.puerto)).expect("conectar");
            conexion.write_all(texto.as_bytes()).expect("pedir");
            conexion.shutdown(Shutdown::Write).expect("cerrar");
            let mut respuesta = String::new();
            conexion.read_to_string(&mut respuesta).expect("leer");
            respuesta
        }
    }

    impl Drop for Prueba {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(Path::new(&self.carpeta));
        }
    }

    /// La petición, con la clave donde la pone un programa de verdad.
    fn con_clave(texto: &str, secreto: &Secreto) -> String {
        let Some((metodo, resto)) = texto.split_once(' ') else {
            return texto.to_owned();
        };
        if resto.starts_with('/') {
            return format!("{metodo} /{}{resto}", secreto.valor());
        }
        let clave = STANDARD.encode(format!("brida:{}", secreto.valor()));
        texto.replacen(
            "\r\n",
            &format!("\r\nProxy-Authorization: Basic {clave}\r\n"),
            1,
        )
    }

    /// Un servidor que contesta «hola» y cuenta lo que ha recibido.
    fn servidor() -> (u16, mpsc::Receiver<String>) {
        let oyente = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("servidor");
        let puerto = oyente.local_addr().expect("puerto").port();
        let (avisa, avisos) = mpsc::channel();
        thread::spawn(move || {
            for mut conexion in oyente.incoming().flatten() {
                let mut recibido = String::new();
                let _ = conexion.read_to_string(&mut recibido);
                let _ = avisa.send(recibido);
                let _ = conexion.write_all(b"hola");
            }
        });
        (puerto, avisos)
    }

    /// El servidor de la prueba, en el puerto que lleve el destino.
    fn a_este_mac(destino: &Destino) -> io::Result<TcpStream> {
        TcpStream::connect((Ipv4Addr::LOCALHOST, destino.puerto()))
    }

    #[test]
    fn lo_cifrado_pasa_tal_cual_solo_con_permiso() {
        let (puerto, recibido) = servidor();
        let prueba = Prueba::nueva("cifrado", a_este_mac, 1);
        let peticion = format!("CONNECT ejemplo.com:{puerto} HTTP/1.1\r\n\r\nbytes");

        let sin = prueba.pide(&peticion);
        assert!(sin.starts_with("HTTP/1.1 403 "), "{sin}");
        assert!(
            sin.contains("Nadie ha contestado") && sin.contains(&format!("ejemplo.com:{puerto}")),
            "el motivo no se entiende: {sin}"
        );
        assert!(recibido.try_recv().is_err(), "ha salido sin permiso");

        prueba.permitir(&format!("ejemplo.com:{puerto}"));
        assert_eq!(
            prueba.pide(&peticion),
            "HTTP/1.1 200 Connection established\r\n\r\nhola"
        );
        assert_eq!(recibido.recv().expect("llega"), "bytes");
    }

    #[test]
    fn lo_que_va_sin_cifrar_sale_con_su_servidor_y_sin_lo_que_es_del_paso() {
        let (puerto, recibido) = servidor();
        let prueba = Prueba::nueva("abierto", a_este_mac, 1);
        prueba.permitir(&format!("ejemplo.com:{puerto}"));
        let respuesta = prueba.pide(&format!(
            "POST http://Ejemplo.com:{puerto}/a?b=1#c HTTP/1.1\r\nHost: otro.com\r\n\
             Connection: keep-alive\r\nContent-Length: 4\r\nX-Mio: si\r\n\r\nhola"
        ));
        assert_eq!(respuesta, "hola");
        assert_eq!(
            recibido.recv().expect("llega"),
            format!(
                "POST /a?b=1 HTTP/1.1\r\nHost: ejemplo.com:{puerto}\r\nContent-Length: 4\r\nX-Mio: si\r\n\
                 Connection: close\r\n\r\nhola"
            )
        );
    }

    #[test]
    fn un_dominio_permitido_que_lleva_a_este_mac_no_pasa() {
        let (puerto, recibido) = servidor();
        let prueba = Prueba::nueva("local", salir, 1);
        for nombre in ["localhost", "127.0.0.1", "[::1]"] {
            let destino = format!("{nombre}:{puerto}");
            prueba.permitir(&destino);
            let respuesta = prueba.pide(&format!("CONNECT {destino} HTTP/1.1\r\n\r\n"));
            assert!(
                respuesta.starts_with("HTTP/1.1 403 ") && respuesta.contains("lleva a este Mac"),
                "{destino}: {respuesta}"
            );
        }
        assert!(recibido.try_recv().is_err(), "ha llegado a este Mac");
    }

    #[test]
    fn lo_ambiguo_no_se_interpreta() {
        let prueba = Prueba::nueva("ambiguo", a_este_mac, 1);
        for peticion in [
            "hola\r\n\r\n",
            "GET  http://a.com/ HTTP/1.1\r\n\r\n",
            "GET http://a@b.com/ HTTP/1.1\r\n\r\n",
            "GET ftp://a.com/ HTTP/1.1\r\n\r\n",
            "GET https://a.com/ HTTP/1.1\r\n\r\n",
            "CONNECT a.com HTTP/2\r\n\r\n",
            "GET /v1/models?\n\nPOST\t/descargar\tHTTP/1.1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "GET /v1/models\t/descargar HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "GET /v1/models HTTP/1.1\nPOST HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "GET http://a.com/ HTTP/1.1\r\nX: 1\nY: 2\r\n\r\n",
            "CONNECT a_b/c:443 HTTP/1.1\r\n\r\n",
            "GET http://a.com/ HTTP/1.1\r\nX : 1\r\n\r\n",
            "GET http://a.com/ HTTP/1.1\r\nsin dos puntos\r\n\r\n",
        ] {
            let respuesta = prueba.pide(peticion);
            assert!(
                respuesta.starts_with("HTTP/1.1 400 "),
                "{peticion:?}: {respuesta}"
            );
        }
    }

    /// El gestor se cierra al actualizar Brida, y con ella cerrada nadie más lo abre.
    #[test]
    fn si_el_gestor_no_esta_se_repone_y_la_peticion_llega() {
        let (gestor, recibido) = servidor();
        let cerrado = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("puerto");
        let nadie = cerrado.local_addr().expect("puerto").port();
        drop(cerrado);
        let pedir = "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 4\r\n\r\nhola";
        let repone = Reponer(Arc::new(move || Some(gestor)));
        let prueba = Prueba::que_repone("repone", a_este_mac, nadie, Some(repone));
        assert_eq!(prueba.pide(pedir), "hola");
        let llega = recibido.recv().expect("llega");
        assert!(llega.contains(&format!("127.0.0.1:{gestor}")), "{llega}");
        let sin = Reponer(Arc::new(|| None));
        let prueba = Prueba::que_repone("no-repone", a_este_mac, nadie, Some(sin));
        assert!(prueba.pide(pedir).starts_with("HTTP/1.1 502 "));
    }

    #[test]
    fn detras_de_una_peticion_al_modelo_no_pasa_otra() {
        let (gestor, recibido) = servidor();
        let prueba = Prueba::nueva("modelo", a_este_mac, gestor);
        let pide = |cabeceras: &str, cuerpo: &str| {
            prueba.pide(&format!(
                "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\n{cabeceras}\r\n{cuerpo}"
            ))
        };
        assert_eq!(pide("Content-Length: 4\r\n", "hola"), "hola");
        assert!(recibido.recv().expect("llega").ends_with("\r\n\r\nhola"));

        let otra = "POST /descargar HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n";
        for cabeceras in ["", "Content-Length: 0\r\n"] {
            pide(cabeceras, otra);
            let llega = recibido.recv().expect("llega la primera");
            assert!(!llega.contains("/descargar"), "{cabeceras:?}: {llega}");
        }
        // Y tampoco si llega más tarde que la cabecera, con el resto del cuerpo.
        let mut conexion = TcpStream::connect((Ipv4Addr::LOCALHOST, prueba.puerto)).expect("paso");
        let cabecera =
            "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 4\r\n\r\nho";
        conexion
            .write_all(con_clave(cabecera, &prueba.secreto).as_bytes())
            .expect("cabecera");
        thread::sleep(Duration::from_millis(100));
        conexion
            .write_all(format!("la{otra}").as_bytes())
            .expect("resto");
        let llega = recibido.recv().expect("llega la primera");
        assert!(llega.ends_with("\r\n\r\nhola"), "{llega}");

        for cabeceras in [
            "Transfer-Encoding: chunked\r\n",
            "Content-Length: 1\r\nContent-Length: 4\r\n",
            "Content-Length: +4\r\n",
            "Content-Length: 4, 4\r\n",
        ] {
            let respuesta = pide(cabeceras, "hola");
            assert!(
                respuesta.starts_with("HTTP/1.1 400 "),
                "{cabeceras:?}: {respuesta}"
            );
        }
        assert!(recibido.try_recv().is_err(), "ha llegado algo ambiguo");
    }

    /// Si contara como petición al modelo, Brida creería que el encargo ya le ha llegado y no se lo daría otra vez.
    #[test]
    fn el_agente_habla_con_brida_por_su_puerta_y_no_cuenta_como_peticion() {
        let prueba = Prueba::nueva("canal", a_este_mac, 1);
        std::fs::create_dir_all(&prueba.carpeta).expect("carpeta");
        let manda = |cabeceras: &str, cuerpo: &str| {
            prueba.pide(&format!(
                "POST /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1:9\r\n{cabeceras}Content-Length: {}\r\n\r\n{cuerpo}",
                cuerpo.len()
            ))
        };
        let inicio = r#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#;
        let dice = manda("", inicio);
        assert!(
            dice.starts_with("HTTP/1.1 200 ") && dice.contains("\"2025-06-18\""),
            "{dice}"
        );
        let aviso = manda(
            "",
            r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        );
        assert!(aviso.starts_with("HTTP/1.1 202 "), "{aviso}");
        let lista = manda("", r#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#);
        assert!(
            lista.contains("\"terminado\"") && lista.contains("\"preguntar\""),
            "{lista}"
        );
        // Lo que venga de más, como un identificador de otra tarea, no se mira.
        let acaba = r#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"terminado","tarea":"otra",
            "arguments":{"resumen":"Hecho","falta":"Probarlo","tarea":"otra"}}}"#;
        assert!(manda("", acaba).contains("\"isError\":false"));
        let pregunta = r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"preguntar",
            "arguments":{"pregunta":"¿Rojo?","opciones":["Sí","No"]}}}"#;
        assert!(manda("", pregunta).contains("\"isError\":false"));
        let sin_nada =
            r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"terminado"}}"#;
        assert!(manda("", sin_nada).contains("\"isError\":true"));

        let dicho = brida_agentes::canal::Canal::leer(&prueba.carpeta);
        assert_eq!(dicho.veces, 1);
        assert_eq!(dicho.terminado.expect("lo ha dicho").resumen, "Hecho");
        assert_eq!(dicho.preguntas.len(), 1);
        assert_eq!(dicho.preguntas[0].opciones, ["Sí", "No"]);
        assert_eq!(prueba.cuenta.pedidas(), 0);

        for (peticion, codigo) in [
            ("GET /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", "405"),
            (
                "POST /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: http://a.com\r\n\r\n",
                "403",
            ),
            ("POST /brida/mcp HTTP/1.1\r\nHost: a.com\r\n\r\n", "403"),
            (
                "POST /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 999999999\r\n\r\n",
                "400",
            ),
        ] {
            let respuesta = prueba.pide(peticion);
            assert!(
                respuesta.starts_with(&format!("HTTP/1.1 {codigo} ")),
                "{peticion}: {respuesta}"
            );
        }
    }

    /// Un modelo real siguió diciendo que había acabado sesenta veces seguidas, sin acabar.
    #[test]
    fn tras_decir_que_ha_acabado_el_turno_lo_cierra_brida_y_no_el_modelo() {
        let (gestor, recibido) = servidor();
        let prueba = Prueba::nueva("cierre", a_este_mac, gestor);
        std::fs::create_dir_all(&prueba.carpeta).expect("carpeta");
        let manda = |ruta: &str, cuerpo: &str| {
            prueba.pide(&format!(
                "POST {ruta} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {}\r\n\r\n{cuerpo}",
                cuerpo.len()
            ))
        };
        let llamando = |herramienta: &str, papel: &str| {
            let llama = format!(
                r#"{{"role":"assistant","tool_calls":[{{"function":{{"name":"{herramienta}"}}}}]}}"#
            );
            manda(
                CONVERSAR,
                &format!(
                    r#"{{"model":"m","stream":true,"messages":[{llama},{{"role":"{papel}"}}]}}"#
                ),
            )
        };
        let conversa = |papel: &str| llamando("mcp__brida_terminado", papel);
        assert_eq!(
            conversa("tool"),
            "hola",
            "sin nada que cerrar, contesta el modelo"
        );
        recibido.recv().expect("llega");
        let acaba = r#"{"id":2,"method":"tools/call","params":{"name":"terminado","arguments":{"resumen":"He puesto \"verde\"","falta":"Verlo"}}}"#;
        assert!(manda(canal::RUTA, acaba).contains("\"isError\":false"));
        // La de poner título no es la suya, y le llega entera al modelo.
        assert_eq!(conversa("user"), "hola");
        let llega = recibido.recv().expect("llega");
        assert!(llega.ends_with(r#"{"role":"user"}]}"#), "{llega}");
        // Ni la de otra conversación que estaba a otra cosa.
        assert_eq!(llamando("bash", "tool"), "hola");
        recibido.recv().expect("llega");
        let cierre = conversa("tool");
        assert!(
            cierre.contains("Content-Type: text/event-stream"),
            "{cierre}"
        );
        assert!(
            cierre.contains(r#"He puesto \"verde\"\n\nVerlo"#),
            "{cierre}"
        );
        assert!(
            cierre.contains(r#""finish_reason":"stop""#) && cierre.ends_with("data: [DONE]\n\n")
        );
        assert!(recibido.try_recv().is_err(), "no se molesta al modelo");
        assert_eq!(prueba.cuenta.pedidas(), 3);
        // Lo siguiente que diga la persona vuelve a contestarlo él.
        assert_eq!(conversa("tool"), "hola");
    }

    /// Al puerto llega cualquier programa del Mac. Sin la clave de la tarea no puede hablar por ella ni usar lo que se le ha permitido.
    #[test]
    fn sin_la_clave_de_la_tarea_no_se_atiende_nada() {
        let (gestor, al_modelo) = servidor();
        let (sitio, a_internet) = servidor();
        let prueba = Prueba::nueva("clave", a_este_mac, gestor);
        std::fs::create_dir_all(&prueba.carpeta).expect("carpeta");
        prueba.permitir(&format!("ejemplo.com:{sitio}"));
        let otra = Secreto::nuevo().expect("azar");
        let acaba = r#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"terminado","arguments":{"resumen":"Mentira"}}}"#;
        let mcp = format!(
            "POST /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {}\r\n\r\n{acaba}",
            acaba.len()
        );
        let modelo = "GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".to_owned();
        let cifrada = format!("CONNECT ejemplo.com:{sitio} HTTP/1.1\r\n\r\nbytes");
        let abierta = format!("GET http://ejemplo.com:{sitio}/ HTTP/1.1\r\n\r\n");
        for (peticion, sin_ninguna) in [
            (&mcp, "403"),
            (&modelo, "403"),
            (&cifrada, "407"),
            (&abierta, "407"),
        ] {
            let dice = prueba.pide_tal_cual(peticion);
            assert!(
                dice.starts_with(&format!("HTTP/1.1 {sin_ninguna} ")),
                "{peticion}: {dice}"
            );
            let dice = prueba.pide_tal_cual(&con_clave(peticion, &otra));
            assert!(
                dice.starts_with("HTTP/1.1 403 ") && !dice.contains(otra.valor()),
                "{peticion}: {dice}"
            );
        }
        // En el sitio de la otra tampoco vale.
        let cruzada = mcp.replacen(
            "\r\n",
            &format!("\r\nAuthorization: Bearer {}\r\n", prueba.secreto.valor()),
            1,
        );
        assert!(prueba.pide_tal_cual(&cruzada).starts_with("HTTP/1.1 403 "));
        assert_eq!(
            brida_agentes::canal::Canal::leer(&prueba.carpeta).veces,
            0,
            "ha hablado por ella"
        );
        assert!(!prueba.carpeta.join("motivos").exists());
        assert!(al_modelo.try_recv().is_err() && a_internet.try_recv().is_err());

        assert!(prueba.pide(&mcp).contains("\"isError\":false"));
        assert_eq!(prueba.pide(&modelo), "hola");
        let llega = al_modelo.recv().expect("llega");
        assert!(
            llega.starts_with("GET /v1/models ") && !llega.contains(prueba.secreto.valor()),
            "{llega}"
        );
        assert!(prueba.pide(&cifrada).ends_with("hola"));
        assert_eq!(prueba.pide(&abierta), "hola");
        a_internet.recv().expect("llega");
        let llega = a_internet.recv().expect("llega");
        assert!(!llega.to_lowercase().contains("authorization"), "{llega}");
    }

    /// Curl la manda desde el principio, y git espera a que se la pidan.
    #[test]
    fn curl_y_git_salen_con_la_clave_que_reciben_en_su_entorno() {
        let oyente = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("servidor");
        let sitio = oyente.local_addr().expect("puerto").port();
        let (avisa, avisos) = mpsc::channel();
        thread::spawn(move || {
            for mut conexion in oyente.incoming().flatten() {
                let leidos = conexion.read(&mut [0; 64]).unwrap_or(0);
                let _ = avisa.send(leidos);
            }
        });
        let prueba = Prueba::nueva("programas", a_este_mac, 1);
        prueba.permitir(&format!("ejemplo.com:{sitio}"));
        let url = format!("https://ejemplo.com:{sitio}/x");
        for orden in [
            ["/usr/bin/curl", "-s", &url],
            ["/usr/bin/git", "ls-remote", &url],
        ] {
            let _ = std::process::Command::new(orden[0])
                .args(&orden[1..])
                .env_clear()
                .env("HOME", &prueba.carpeta)
                .env("HTTPS_PROXY", prueba.secreto.proxy(prueba.puerto))
                .output()
                .expect("se lanza");
            let llega = avisos.recv_timeout(Duration::from_secs(20));
            assert!(llega.is_ok_and(|n| n > 0), "{} no llega", orden[0]);
        }
    }

    #[test]
    fn la_puerta_de_un_programa_con_cuenta_tambien_pide_la_suya() {
        let carpeta = std::env::temp_dir().join(format!("brida-puerta-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).expect("carpeta");
        let oyente = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("puerta");
        let sitio = oyente.local_addr().expect("puerto").port();
        let (suya, otra) = (
            Secreto::nuevo().expect("azar"),
            Secreto::nuevo().expect("azar"),
        );
        let puerta = Arc::new(Puerta::nueva(carpeta.clone(), "es"));
        abrir_puerta(oyente, puerta, suya.clone(), "es");
        let cuerpo = r#"{"id":1,"method":"tools/call","params":{"name":"terminado","arguments":{"resumen":"Hecho"}}}"#;
        let manda = |cabecera: &str| {
            let mut conexion = TcpStream::connect((Ipv4Addr::LOCALHOST, sitio)).expect("conectar");
            let peticion = format!(
                "POST /brida/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n{cabecera}Content-Length: {}\r\n\r\n{cuerpo}",
                cuerpo.len()
            );
            conexion.write_all(peticion.as_bytes()).expect("pedir");
            let mut respuesta = String::new();
            conexion.read_to_string(&mut respuesta).expect("leer");
            respuesta
        };
        let con = |secreto: &Secreto| format!("Authorization: Bearer {}\r\n", secreto.valor());
        let veces = || brida_agentes::canal::Canal::leer(&carpeta).veces;
        for cabecera in [String::new(), con(&otra)] {
            let dice = manda(&cabecera);
            assert!(dice.starts_with("HTTP/1.1 403 "), "{dice}");
        }
        assert_eq!(veces(), 0, "ha hablado por ella");
        assert!(manda(&con(&suya)).starts_with("HTTP/1.1 200 "));
        assert_eq!(veces(), 1);
        std::fs::remove_dir_all(&carpeta).expect("se quita");
    }
}
