//! Mensajes entre el panel (la vista de Brida) y la sesión (el proceso que tiene el programa).
//!
//! Cada mensaje es `tipo` (1 byte), longitud (4 bytes, little endian) y contenido. Los dos extremos van siempre en la misma
//! versión de Brida salvo tras actualizarla con sesiones abiertas: por eso el saludo lleva [`VERSION`].
//!
//! **Lo que no puede cambiar nunca**, porque una Brida nueva lo habla con las sesiones que dejó la anterior: el formato de los
//! mensajes, el reto con el que empieza toda conexión ([`entrar`]), el principio del saludo, [`Peticion::Quien`] con su [`Informe`],
//! [`Peticion::Terminar`] y [`Aviso::Adios`].

pub mod colores;
pub mod estado;

use std::{
    ffi::{CStr, OsStr},
    fs,
    io::{self, Read, Write},
    os::{
        fd::AsRawFd,
        unix::{
            ffi::OsStrExt,
            fs::symlink,
            net::{UnixListener, UnixStream},
        },
    },
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use colores::Colores;
use stencil_term::{RelayedBlob, RelayedImage};

/// Versión del protocolo y del formato de la instantánea.
pub const VERSION: u8 = 3;
/// Tope de un mensaje: una instantánea con 100.000 líneas comprimidas cabe de sobra.
const TOPE: usize = 256 << 20;

/// Lo que se espera a que el otro lado conteste al principio. Es enseguida salvo que el Mac esté ahogado.
pub const PLAZO: Duration = Duration::from_secs(5);

/// Un número al azar que quien se conecta tiene que devolver antes que nada.
///
/// macOS dice qué programa hay al otro lado cuando se le pregunta, no quién escribió lo que ya ha llegado: uno cualquiera podría dejar
/// sus órdenes y convertirse en Brida con `exec`. Ese ya no contesta al reto.
pub type Reto = [u8; 16];

/// Lo que el panel pide a la sesión.
#[derive(Debug, PartialEq, Eq)]
pub enum Peticion {
    /// Primer mensaje: columnas, filas y tamaño de celda en píxeles; apariencia oscura.
    Saludo { medida: Medida, oscuro: bool },
    /// Los colores que se le dicen al programa si los pregunta.
    Colores(Box<Colores>),
    /// Entrada para el programa.
    Escribir(Vec<u8>),
    /// El panel cambió de tamaño.
    Medir(Medida),
    /// Pegado, que la sesión envuelve si el programa lo pidió, y lo mismo en otros formatos (tipo MIME y contenido).
    Pegar(String, Vec<(String, Vec<u8>)>),
    /// Borrar pantalla e historial.
    Limpiar,
    /// Terminar el programa. Cerrar la conexión no lo hace.
    Terminar,
    /// Qué sesión es, sin abrirla.
    Quien,
    /// El [`Reto`] recibido. Lo primero que se manda.
    Respuesta(Reto),
    /// El saludo de otra versión de Brida, con la que no se entiende.
    OtraVersion,
}

/// Lo que una sesión cuenta de sí misma a cualquier versión de Brida.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Informe {
    /// La [`VERSION`] que habla.
    pub version: u8,
    /// La carpeta en la que empezó el programa.
    pub carpeta: PathBuf,
    /// Lo que hace, como lo escribe [`estado::en_linea`].
    pub estado: String,
}

/// Por qué la sesión no atiende a un panel. El programa sigue.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Motivo {
    /// El panel es de otra versión de Brida.
    OtraVersion = 1,
    /// Quien se conecta no es Brida.
    Ajeno = 2,
    /// Se ha abierto en otro panel, y solo la enseña uno.
    AbiertaEnOtro = 3,
}

/// Lo que la sesión cuenta al panel.
#[derive(Debug, PartialEq, Eq)]
pub enum Aviso {
    /// La pantalla entera, con historial y superficies, y si el programa puede dibujar su interfaz nativa. Lo decide la sesión,
    /// que sabe qué arrancó; el panel solo lo obedece.
    Instantanea { nativo: bool, pantalla: Vec<u8> },
    /// Salida del programa. Donde había una imagen o un adjunto va una referencia: llegan antes, en los dos siguientes.
    Salida(Vec<u8>),
    /// Una imagen ya decodificada. La lee la sesión, que no tiene los permisos de Brida, y no el panel.
    Imagen(RelayedImage),
    /// Un adjunto de la interfaz nativa.
    Adjunto(RelayedBlob),
    /// El programa lee sin eco: una contraseña.
    Secreto(bool),
    /// El programa terminó con este código.
    Fin(i32),
    /// Lo primero que manda la sesión, cuando ha comprobado quién se conecta.
    Reto(Reto),
    /// La respuesta a [`Peticion::Quien`].
    Informe(Informe),
    /// La sesión deja de atender a este panel.
    Adios(Motivo),
}

/// Tamaño del terminal en celdas y de cada celda en píxeles.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Medida {
    pub columnas: u16,
    pub filas: u16,
    pub celda_ancho: u16,
    pub celda_alto: u16,
}

impl Medida {
    fn bytes(self) -> [u8; 8] {
        let mut b = [0; 8];
        for (hueco, valor) in b.as_chunks_mut().0.iter_mut().zip([
            self.columnas,
            self.filas,
            self.celda_ancho,
            self.celda_alto,
        ]) {
            *hueco = valor.to_le_bytes();
        }
        b
    }

    fn leer(b: &[u8]) -> io::Result<Self> {
        let valor = |i: usize| {
            b.get(i..i + 2)
                .map(|v| u16::from_le_bytes([v[0], v[1]]))
                .ok_or_else(roto)
        };
        let medida = Self {
            columnas: valor(0)?,
            filas: valor(2)?,
            celda_ancho: valor(4)?,
            celda_alto: valor(6)?,
        };
        if medida.columnas == 0 || medida.filas == 0 {
            Err(roto())
        } else {
            Ok(medida)
        }
    }
}

fn roto() -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, "mensaje de sesión no válido")
}

fn enviar(a: &mut impl Write, tipo: u8, partes: &[&[u8]]) -> io::Result<()> {
    let largo: usize = partes.iter().map(|p| p.len()).sum();
    let largo = u32::try_from(largo)
        .ok()
        .filter(|l| *l as usize <= TOPE)
        .ok_or_else(roto)?;
    let mut mensaje = Vec::with_capacity(5 + largo as usize);
    mensaje.push(tipo);
    mensaje.extend_from_slice(&largo.to_le_bytes());
    for parte in partes {
        mensaje.extend_from_slice(parte);
    }
    a.write_all(&mensaje)
}

fn recibir(de: &mut impl Read) -> io::Result<(u8, Vec<u8>)> {
    let mut cabecera = [0; 5];
    de.read_exact(&mut cabecera)?;
    let largo = u32::from_le_bytes([cabecera[1], cabecera[2], cabecera[3], cabecera[4]]) as usize;
    if largo > TOPE {
        return Err(roto());
    }
    let mut cuerpo = vec![0; largo];
    de.read_exact(&mut cuerpo)?;
    Ok((cabecera[0], cuerpo))
}

/// Añade un trozo con su longitud delante.
fn poner(a: &mut Vec<u8>, trozo: &[u8]) {
    a.extend_from_slice(&(trozo.len() as u64).to_le_bytes());
    a.extend_from_slice(trozo);
}

/// Separa del principio de `de` un trozo escrito con [`poner`].
fn quitar<'a>(de: &mut &'a [u8]) -> io::Result<&'a [u8]> {
    let (largo, resto) = de.split_first_chunk().ok_or_else(roto)?;
    let largo = usize::try_from(u64::from_le_bytes(*largo)).map_err(|_| roto())?;
    let (trozo, resto) = resto.split_at_checked(largo).ok_or_else(roto)?;
    *de = resto;
    Ok(trozo)
}

fn quitar_texto(de: &mut &[u8]) -> io::Result<String> {
    String::from_utf8(quitar(de)?.to_vec()).map_err(|_| roto())
}

impl Peticion {
    /// Escribe la petición.
    ///
    /// # Errors
    /// La conexión se cortó.
    pub fn enviar(&self, a: &mut impl Write) -> io::Result<()> {
        match self {
            Self::Saludo { medida, oscuro } => {
                enviar(a, b'S', &[&[VERSION, u8::from(*oscuro)], &medida.bytes()])
            }
            Self::Colores(colores) => enviar(a, b'T', &[&colores.bytes()]),
            Self::Escribir(bytes) => enviar(a, b'W', &[bytes]),
            Self::Medir(medida) => enviar(a, b'R', &[&medida.bytes()]),
            Self::Pegar(texto, otros) => {
                let mut cuerpo = Vec::new();
                poner(&mut cuerpo, texto.as_bytes());
                for (tipo, contenido) in otros {
                    poner(&mut cuerpo, tipo.as_bytes());
                    poner(&mut cuerpo, contenido);
                }
                enviar(a, b'P', &[&cuerpo])
            }
            Self::Limpiar => enviar(a, b'C', &[]),
            Self::Terminar => enviar(a, b'K', &[]),
            Self::Quien => enviar(a, b'Q', &[]),
            Self::Respuesta(reto) => enviar(a, b'r', &[reto]),
            Self::OtraVersion => enviar(a, b'S', &[&[0]]),
        }
    }

    /// Lee la siguiente petición.
    ///
    /// # Errors
    /// La conexión se cortó o el mensaje no es válido.
    pub fn recibir(de: &mut impl Read) -> io::Result<Self> {
        let (tipo, cuerpo) = recibir(de)?;
        Ok(match tipo {
            b'S' if cuerpo.first() == Some(&VERSION) && cuerpo.len() == 10 => Self::Saludo {
                medida: Medida::leer(&cuerpo[2..])?,
                oscuro: cuerpo[1] != 0,
            },
            b'S' if cuerpo.first().is_some_and(|v| *v != VERSION) => Self::OtraVersion,
            b'T' => Self::Colores(Box::new(Colores::leer(&cuerpo).ok_or_else(roto)?)),
            b'W' => Self::Escribir(cuerpo),
            b'R' => Self::Medir(Medida::leer(&cuerpo)?),
            b'P' => {
                let mut resto = cuerpo.as_slice();
                let texto = quitar_texto(&mut resto)?;
                let mut otros = Vec::new();
                while !resto.is_empty() {
                    otros.push((quitar_texto(&mut resto)?, quitar(&mut resto)?.to_vec()));
                }
                Self::Pegar(texto, otros)
            }
            b'C' => Self::Limpiar,
            b'K' => Self::Terminar,
            b'Q' => Self::Quien,
            b'r' => Self::Respuesta(cuerpo.as_slice().try_into().map_err(|_| roto())?),
            _ => return Err(roto()),
        })
    }
}

impl Aviso {
    /// Escribe el aviso.
    ///
    /// # Errors
    /// La conexión se cortó.
    pub fn enviar(&self, a: &mut impl Write) -> io::Result<()> {
        match self {
            Self::Instantanea { nativo, pantalla } => {
                enviar(a, b's', &[&[u8::from(*nativo)], pantalla])
            }
            Self::Salida(bytes) => enviar(a, b'o', &[bytes]),
            Self::Imagen(i) => {
                let mut cabecera = i.serial.to_le_bytes().to_vec();
                cabecera.extend_from_slice(&i.width.to_le_bytes());
                cabecera.extend_from_slice(&i.height.to_le_bytes());
                cabecera.push(u8::from(i.opaque));
                poner(&mut cabecera, &i.command);
                enviar(a, b'i', &[&cabecera, &i.pixels])
            }
            Self::Adjunto(b) => {
                let mut cabecera = Vec::new();
                poner(&mut cabecera, b.id.as_bytes());
                poner(&mut cabecera, b.mime.as_bytes());
                enviar(a, b'b', &[&cabecera, &b.bytes])
            }
            Self::Secreto(si) => enviar(a, b'p', &[&[u8::from(*si)]]),
            Self::Fin(codigo) => enviar(a, b'x', &[&codigo.to_le_bytes()]),
            Self::Informe(i) => {
                let mut cuerpo = vec![i.version];
                poner(&mut cuerpo, i.carpeta.as_os_str().as_bytes());
                poner(&mut cuerpo, i.estado.as_bytes());
                enviar(a, b'q', &[&cuerpo])
            }
            Self::Reto(reto) => enviar(a, b'r', &[reto]),
            Self::Adios(motivo) => enviar(a, b'a', &[&[*motivo as u8]]),
        }
    }

    /// Lee el siguiente aviso.
    ///
    /// # Errors
    /// La conexión se cortó o el mensaje no es válido.
    pub fn recibir(de: &mut impl Read) -> io::Result<Self> {
        let (tipo, cuerpo) = recibir(de)?;
        Ok(match (tipo, cuerpo.as_slice()) {
            (b's', [nativo, pantalla @ ..]) => Self::Instantanea {
                nativo: *nativo != 0,
                pantalla: pantalla.to_vec(),
            },
            (b'o', _) => Self::Salida(cuerpo),
            (b'i', resto) => Self::Imagen(leer_imagen(resto).ok_or_else(roto)?),
            (b'b', resto) => {
                let mut resto = resto;
                Self::Adjunto(RelayedBlob {
                    id: quitar_texto(&mut resto)?,
                    mime: quitar_texto(&mut resto)?,
                    bytes: resto.into(),
                })
            }
            (b'p', [si]) => Self::Secreto(*si != 0),
            (b'x', [a, b, c, d]) => Self::Fin(i32::from_le_bytes([*a, *b, *c, *d])),
            // Lo que otra versión añada detrás se ignora.
            (b'q', [version, resto @ ..]) => {
                let mut resto = resto;
                Self::Informe(Informe {
                    version: *version,
                    carpeta: OsStr::from_bytes(quitar(&mut resto)?).into(),
                    estado: quitar_texto(&mut resto)?,
                })
            }
            (b'r', reto) => Self::Reto(reto.try_into().map_err(|_| roto())?),
            (b'a', [1, ..]) => Self::Adios(Motivo::OtraVersion),
            (b'a', [2, ..]) => Self::Adios(Motivo::Ajeno),
            (b'a', [3, ..]) => Self::Adios(Motivo::AbiertaEnOtro),
            _ => return Err(roto()),
        })
    }
}

/// Nada si los píxeles no son los que dice su tamaño.
fn leer_imagen(de: &[u8]) -> Option<RelayedImage> {
    let (serial, de) = de.split_first_chunk()?;
    let (ancho, de) = de.split_first_chunk()?;
    let (alto, de) = de.split_first_chunk()?;
    let (opaca, mut resto) = de.split_first()?;
    let (width, height) = (u32::from_le_bytes(*ancho), u32::from_le_bytes(*alto));
    let command = quitar(&mut resto).ok()?.to_vec();
    let esperados = u64::from(width) * u64::from(height) * 4;
    (esperados == resto.len() as u64).then(|| RelayedImage {
        serial: u64::from_le_bytes(*serial),
        command,
        width,
        height,
        opaque: *opaca != 0,
        pixels: Arc::new(resto.to_vec()),
    })
}

/// Lo que macOS admite en la ruta de un socket, con su cero final.
const TOPE_RUTA: usize = 104;

/// La misma ruta, si cabe en un socket. Con un nombre de cuenta largo, Application Support no cabe: se pasa por un enlace corto en
/// la carpeta temporal privada de la cuenta, que se rehace si no lleva a donde debe.
fn que_quepa(socket: &Path) -> io::Result<PathBuf> {
    if socket.as_os_str().len() < TOPE_RUTA {
        return Ok(socket.to_owned());
    }
    let (Some(carpeta), Some(nombre)) = (socket.parent(), socket.file_name()) else {
        return Err(roto());
    };
    // FNV-1a, recortado a 40 bits: basta para que dos carpetas de la misma cuenta no compartan enlace. No puede ser más largo: con
    // los 49 de la carpeta temporal y los 41 de una sesión que se llama como un UUID, justo cabe.
    let huella = carpeta
        .as_os_str()
        .as_bytes()
        .iter()
        .fold(0xcbf2_9ce4_8422_2325_u64, |h, b| {
            (h ^ u64::from(*b)).wrapping_mul(0x0100_0000_01b3)
        });
    let enlace = temporal_de_la_cuenta()?.join(format!("b-{:010x}", huella & 0xff_ffff_ffff));
    if fs::read_link(&enlace).ok().as_deref() != Some(carpeta) {
        match fs::remove_file(&enlace) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => symlink(carpeta, &enlace)?,
        }
    }
    Ok(enlace.join(nombre))
}

/// La carpeta temporal que macOS da a cada cuenta. No se lee de `TMPDIR`, que puede venir cambiada.
fn temporal_de_la_cuenta() -> io::Result<PathBuf> {
    let mut ruta = [0_u8; 1024];
    // SAFETY: el puntero y el tamaño son los de `ruta`.
    let largo = unsafe {
        libc::confstr(
            libc::_CS_DARWIN_USER_TEMP_DIR,
            ruta.as_mut_ptr().cast(),
            ruta.len(),
        )
    };
    if largo == 0 || largo > ruta.len() {
        return Err(io::Error::last_os_error());
    }
    let ruta = CStr::from_bytes_until_nul(&ruta).map_err(|_| roto())?;
    Ok(Path::new(OsStr::from_bytes(ruta.to_bytes())).to_owned())
}

/// Se conecta a la sesión que escucha en `socket`.
///
/// # Errors
/// No hay sesión o no es de esta cuenta.
pub fn conectar(socket: &Path) -> io::Result<UnixStream> {
    let conexion = UnixStream::connect(que_quepa(socket)?)?;
    if misma_cuenta(&conexion) {
        Ok(conexion)
    } else {
        Err(io::Error::other("la sesión es de otra cuenta"))
    }
}

/// Contesta al reto con el que empieza la conexión. Hasta entonces la sesión no atiende nada.
///
/// # Errors
/// La sesión no contesta a tiempo o no nos reconoce ([`io::ErrorKind::PermissionDenied`]).
pub fn presentarse(conexion: &mut UnixStream) -> io::Result<()> {
    conexion.set_read_timeout(Some(PLAZO))?;
    match Aviso::recibir(conexion)? {
        Aviso::Reto(reto) => Peticion::Respuesta(reto).enviar(conexion)?,
        Aviso::Adios(_) => return Err(io::ErrorKind::PermissionDenied.into()),
        _ => return Err(roto()),
    }
    conexion.set_read_timeout(None)
}

/// Se conecta a la sesión de `socket` y se presenta.
///
/// # Errors
/// Los de [`conectar`] y [`presentarse`].
pub fn entrar(socket: &Path) -> io::Result<UnixStream> {
    let mut conexion = conectar(socket)?;
    presentarse(&mut conexion)?;
    Ok(conexion)
}

/// Un reto nuevo.
///
/// # Errors
/// macOS no da números al azar.
pub fn reto() -> io::Result<Reto> {
    let mut reto = [0; 16];
    // SAFETY: el puntero y el tamaño son los de `reto`.
    if unsafe { libc::getentropy(reto.as_mut_ptr().cast(), reto.len()) } == 0 {
        Ok(reto)
    } else {
        Err(io::Error::last_os_error())
    }
}

/// Escucha en `socket`.
///
/// # Errors
/// La ruta está ocupada o no se puede escribir.
pub fn escuchar(socket: &Path) -> io::Result<UnixListener> {
    UnixListener::bind(que_quepa(socket)?)
}

/// Si al otro lado del socket está la misma cuenta. Los permisos de la carpeta ya lo impiden; esto lo comprueba.
pub fn misma_cuenta(conexion: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    // SAFETY: el descriptor vive lo que `conexion` y los dos punteros son variables locales.
    unsafe {
        libc::getpeereid(conexion.as_raw_fd(), &raw mut uid, &raw mut gid) == 0
            && uid == libc::getuid()
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn ida_y_vuelta() {
        let medida = Medida {
            columnas: 120,
            filas: 40,
            celda_ancho: 16,
            celda_alto: 34,
        };
        let todas = [
            Peticion::Saludo {
                medida,
                oscuro: true,
            },
            Peticion::Colores(Box::new(
                Colores::leer(&(0..60).collect::<Vec<u8>>()).expect("son los justos"),
            )),
            Peticion::Escribir(b"\x1b[A".to_vec()),
            Peticion::Medir(medida),
            Peticion::Pegar("línea 1\n中文".into(), Vec::new()),
            Peticion::Pegar(String::new(), vec![("image/png".into(), vec![0, 255, 7])]),
            Peticion::Quien,
            Peticion::Respuesta([7; 16]),
            Peticion::OtraVersion,
            Peticion::Limpiar,
            Peticion::Terminar,
        ];
        let mut hilo = Vec::new();
        todas
            .iter()
            .for_each(|p| p.enviar(&mut hilo).expect("a memoria"));
        let mut lector = hilo.as_slice();
        for p in &todas {
            assert_eq!(&Peticion::recibir(&mut lector).expect("válida"), p);
        }
    }

    #[test]
    fn los_avisos_van_y_vuelven() {
        let todos = [
            Aviso::Instantanea {
                nativo: true,
                pantalla: vec![1, 2, 3],
            },
            Aviso::Instantanea {
                nativo: false,
                pantalla: Vec::new(),
            },
            Aviso::Salida(b"hola".to_vec()),
            Aviso::Imagen(RelayedImage {
                serial: 7,
                command: b"a=T,f=100".to_vec(),
                width: 1,
                height: 2,
                opaque: true,
                pixels: Arc::new((0..8).collect()),
            }),
            Aviso::Adjunto(RelayedBlob {
                id: "ab12".into(),
                mime: "image/png".into(),
                bytes: [1, 2, 3].into(),
            }),
            Aviso::Secreto(true),
            Aviso::Fin(-1),
            Aviso::Informe(Informe {
                version: 9,
                carpeta: "/mi carpeta\nrara".into(),
                estado: "trabajando 0 - 40 canción".into(),
            }),
            Aviso::Reto([9; 16]),
            Aviso::Adios(Motivo::OtraVersion),
            Aviso::Adios(Motivo::Ajeno),
            Aviso::Adios(Motivo::AbiertaEnOtro),
        ];
        let mut hilo = Vec::new();
        todos
            .iter()
            .for_each(|a| a.enviar(&mut hilo).expect("a memoria"));
        let mut lector = hilo.as_slice();
        for a in &todos {
            assert_eq!(&Aviso::recibir(&mut lector).expect("válido"), a);
        }
        let mut sin_pixeles = Vec::new();
        let cabecera = [&[0; 8][..], &[9, 0, 0, 0, 9, 0, 0, 0, 0], &[0; 8], &[1, 2, 3, 4]];
        enviar(&mut sin_pixeles, b'i', &cabecera).expect("a memoria");
        assert!(
            Aviso::recibir(&mut sin_pixeles.as_slice()).is_err(),
            "una imagen de 9 × 9 con un solo píxel"
        );
        let mut sin_permiso = Vec::new();
        enviar(&mut sin_permiso, b's', &[]).expect("a memoria");
        assert!(
            Aviso::recibir(&mut sin_permiso.as_slice()).is_err(),
            "una pantalla que no dice si es nativa"
        );
    }

    #[test]
    fn una_ruta_larga_tambien_conecta() {
        let base = temporal_de_la_cuenta()
            .expect("la hay")
            .join(format!("brida-prueba-{}", std::process::id()));
        let carpeta = base.join("n".repeat(120));
        fs::create_dir_all(&carpeta).expect("se crea");
        // Como las llama Brida: con un nombre corto cabría cualquier enlace.
        let socket = carpeta.join("0f8fad5b-d9cb-469f-a165-70867728950e.sock");
        assert!(
            UnixListener::bind(&socket).is_err(),
            "la ruta directa no cabe: si cupiera, esta prueba no probaría nada"
        );
        let escucha = escuchar(&socket).expect("escucha por el enlace");
        conectar(&socket).expect("conecta por el enlace");
        drop(escucha);
        let corta = que_quepa(&socket).expect("cabe");
        fs::remove_file(corta.parent().expect("es un enlace")).expect("se quita el enlace");
        fs::remove_dir_all(&base).expect("se borra");
    }

    #[test]
    fn rechaza_lo_que_no_cuadra() {
        let enorme = [b'W', 0xff, 0xff, 0xff, 0xff];
        assert!(
            Peticion::recibir(&mut enorme.as_slice()).is_err(),
            "longitud por encima del tope"
        );
        let mut otra_version = Vec::new();
        enviar(&mut otra_version, b'S', &[&[VERSION + 1, 0], &[0; 8]]).expect("a memoria");
        assert_eq!(
            Peticion::recibir(&mut otra_version.as_slice()).expect("se reconoce"),
            Peticion::OtraVersion
        );
        let mut corta = Vec::new();
        enviar(
            &mut corta,
            b'q',
            &[&[VERSION], &[200, 0, 0, 0, 0, 0, 0, 0], b"/x"],
        )
        .expect("a memoria");
        assert!(
            Aviso::recibir(&mut corta.as_slice()).is_err(),
            "un trozo que dice medir más de lo que hay"
        );
        let mut vacia = Vec::new();
        enviar(&mut vacia, b'R', &[&[0; 8]]).expect("a memoria");
        assert!(
            Peticion::recibir(&mut vacia.as_slice()).is_err(),
            "cero columnas"
        );
    }
}
