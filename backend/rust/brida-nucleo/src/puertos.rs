//! El registro de puertos de los servicios de modelo (`registro_puertos.py`): `servicios.json` es la
//! única fuente y el catálogo lleva una copia. Un puerto guardado es de su modelo aunque esté apagado
//! o lo ocupe otro programa; solo lo cambia el arranque de ese modelo.

use std::collections::BTreeSet;
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::ops::RangeInclusive;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use serde_json::{Map, Value};

use crate::libproc::{self, Ilegible};
use crate::{Cerrojo, Error, RutasBrida, con_plazo, util};

/// El prefijo de los servicios del gestor (`rutas.ETIQUETA + ".modelo."`).
pub const PREFIJO: &str = "ai.gestor-modelos-app.modelo.";

/// `NO_REABREN`: los motores que no abren un puerto que el sistema aún no ha soltado. Qwegn escucha con
/// `NWListener`, que falla aunque se le pida reutilizar la dirección si antes lo tuvo otro servidor.
pub const NO_REABREN: [&str; 1] = ["qwegn"];

/// `PUERTO_MINIMO` y `PUERTO_MAXIMO`.
pub const PUERTOS: RangeInclusive<u64> = 1024..=65535;

/// `leer()`: el registro tal como está ahora; vacío si falta o no se entiende.
#[must_use]
pub fn leer(rutas: &RutasBrida) -> Map<String, Value> {
    match util::leer_json(Path::new(&rutas.servicios())) {
        Some(Value::Object(registro)) => registro,
        _ => Map::new(),
    }
}

/// `_turno(archivo)`: el turno para leer el registro, decidir y guardarlo.
///
/// # Errors
///
/// `Io` si no se puede crear o abrir el archivo del cerrojo.
pub fn turno(rutas: &RutasBrida) -> Result<Cerrojo, Error> {
    let archivo = PathBuf::from(format!("{}.lock", rutas.servicios()));
    if let Some(carpeta) = archivo.parent() {
        std::fs::create_dir_all(carpeta)
            .map_err(|causa| Error::io(format!("crear {}", carpeta.display()), causa))?;
    }
    Cerrojo::tomar(&archivo)
}

/// `puerto_ocupado(puerto)`: si alguien tiene el puerto en el loopback, sin tocar su proceso ni enviarle
/// nada. Uno que se acaba de cerrar (`TIME_WAIT`) está libre, porque casi todos los motores lo reabren
/// (los que no, en [`NO_REABREN`]): darlo por ocupado cambiaría de puerto al modelo que se reinicia.
#[must_use]
pub fn ocupado(puerto: u16) -> bool {
    let destino = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
    if se_abre_sin_reutilizar(puerto) {
        return false;
    }
    // `TcpListener` activa SO_REUSEADDR. También se deja reabrir si alguien escucha en todas las
    // interfaces: lo distingue que conteste.
    let se_reabre = TcpListener::bind(destino).map(drop).is_ok();
    !se_reabre || TcpStream::connect_timeout(&destino, Duration::from_secs(1)).is_ok()
}

/// El `bind` de prueba en `127.0.0.1` sin `SO_REUSEADDR`, que la biblioteca estándar no permite.
fn se_abre_sin_reutilizar(puerto: u16) -> bool {
    // SAFETY: `socket` no toma punteros; el descriptor se cierra abajo.
    let fd = unsafe { libc::socket(libc::AF_INET, libc::SOCK_STREAM, 0) };
    if fd < 0 {
        return false;
    }
    // SAFETY: `sockaddr_in` es un `repr(C)` de enteros planos: en ceros es válido.
    let mut direccion: libc::sockaddr_in = unsafe { std::mem::zeroed() };
    direccion.sin_family = libc::sa_family_t::try_from(libc::AF_INET).unwrap_or(0);
    direccion.sin_port = puerto.to_be();
    direccion.sin_addr.s_addr = u32::from(Ipv4Addr::LOCALHOST).to_be();
    let largo = libc::socklen_t::try_from(size_of::<libc::sockaddr_in>()).unwrap_or(0);
    // SAFETY: `direccion` vive durante la llamada y `largo` es su tamaño.
    let abierto = unsafe { libc::bind(fd, (&raw const direccion).cast(), largo) } == 0;
    // SAFETY: `fd` es el descriptor abierto arriba y no se usa después.
    unsafe { libc::close(fd) };
    abierto
}

/// El patrón de un identificador de modelo que puede ser un servicio:
/// `re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", ident)`.
#[must_use]
pub fn ident_valido(ident: &str) -> bool {
    let b = ident.as_bytes();
    b.len() <= 80
        && b.first().is_some_and(u8::is_ascii_alphanumeric)
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

/// Lo que launchd dice de un servicio ([`en_launchd`]).
#[expect(
    clippy::exhaustive_enums,
    reason = "quien decide tiene que mirar las cuatro: la última no es un «no»"
)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EnLaunchd {
    /// En marcha, con este PID.
    Vivo(i64),
    /// Registrado, pero sin proceso.
    Parado,
    /// No está registrado.
    Desconocido,
    /// `launchctl` no contestó, o no dijo ninguna de las otras tres: no se sabe.
    SinRespuesta,
}

/// Con lo que sale `launchctl list` cuando launchd no conoce el servicio. Con otro código falló él.
const NO_LO_CONOCE: i32 = 113;

/// `_pid_del_servicio(servicio)`: el proceso que launchd tiene para `servicio`.
#[must_use]
pub fn en_launchd(servicio: &str) -> EnLaunchd {
    let mut orden = Command::new("launchctl");
    orden.args(["list", servicio]);
    let Ok(Some(terminado)) = con_plazo(&mut orden, Duration::from_secs(5)) else {
        return EnLaunchd::SinRespuesta;
    };
    let salida = String::from_utf8_lossy(&terminado.stdout);
    let pid = salida
        .split_once("\"PID\" = ")
        .and_then(|(_, resto)| resto.split_once(';'))
        .and_then(|(pid, _)| pid.parse().ok());
    match pid {
        Some(pid) => EnLaunchd::Vivo(pid),
        None if terminado.codigo == 0 => EnLaunchd::Parado,
        None if terminado.codigo == NO_LO_CONOCE => EnLaunchd::Desconocido,
        None => EnLaunchd::SinRespuesta,
    }
}

/// [`en_launchd`] para quien decide con una sola pregunta: la repite, hasta tres veces, si launchd no contesta.
#[must_use]
pub fn en_launchd_con_calma(servicio: &str) -> EnLaunchd {
    let respuestas = (0..3).map(|_| en_launchd(servicio));
    respuestas
        .into_iter()
        .find(|dicho| *dicho != EnLaunchd::SinRespuesta)
        .unwrap_or(EnLaunchd::SinRespuesta)
}

/// `PARADO_S`: los segundos seguidos que tiene que llevar parado un servicio que se vio arrancar para darlo por cerrado.
const PARADO_S: u32 = 3;
/// `SIN_ARRANCAR_S`: y uno que no se vio: launchd deja pasar diez entre dos arranques seguidos del mismo.
const SIN_ARRANCAR_S: u32 = 12;

/// `Arranque`: lo que se ve de un servicio mientras se espera a que responda.
#[derive(Debug, Default)]
pub struct Arranque {
    visto: bool,
    parado: u32,
}

impl Arranque {
    /// `cerrado()`: si `servicio` se cerró al arrancar. Se pregunta una vez por segundo.
    #[must_use]
    pub fn cerrado(&mut self, servicio: &str) -> bool {
        self.anotar(en_launchd(servicio))
    }

    /// Se le ha visto en marcha sin preguntar a launchd.
    pub fn visto(&mut self) {
        self.visto = true;
        self.parado = 0;
    }

    /// Que launchd no conteste o no lo conozca no dice que esté parado.
    fn anotar(&mut self, ahora: EnLaunchd) -> bool {
        self.visto |= matches!(ahora, EnLaunchd::Vivo(_));
        self.parado = if ahora == EnLaunchd::Parado {
            self.parado + 1
        } else {
            0
        };
        self.parado >= if self.visto { PARADO_S } else { SIN_ARRANCAR_S }
    }
}

/// `esperar_a_que_salga(servicio, pid)`: espera a que `pid`, que ya dijo que no carga, deje de ser el proceso de
/// `servicio`: encenderlo antes no haría nada. Que launchd no conteste no dice que haya salido.
pub fn esperar_a_que_salga(servicio: &str, pid: i64) {
    let fin = Instant::now() + Duration::from_secs(5);
    let sigue = |dicho| matches!(dicho, EnLaunchd::SinRespuesta) || dicho == EnLaunchd::Vivo(pid);
    while sigue(en_launchd(servicio)) && Instant::now() < fin {
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// `puerto_propietario(ident, puerto)`: si quien escucha es el servicio de `ident`, según launchd y el núcleo.
///
/// # Errors
///
/// [`Ilegible`] si alguno de los dos no contestó: con eso no se cambia, no se niega ni se arranca nada.
pub fn propietario(ident: &str, puerto: u16) -> Result<bool, Ilegible> {
    if !ident_valido(ident) {
        return Ok(false);
    }
    match en_launchd_con_calma(&format!("{PREFIJO}{ident}")) {
        EnLaunchd::Vivo(pid) => libproc::escucha_el_proceso(puerto, pid),
        EnLaunchd::Parado | EnLaunchd::Desconocido => Ok(false),
        EnLaunchd::SinRespuesta => Err(Ilegible),
    }
}

/// El puerto de una entrada del registro, si es un entero entre 1024 y 65535 (`_es_puerto`).
#[must_use]
pub fn de_entrada(entrada: Option<&Value>) -> Option<u64> {
    entrada?
        .get("puerto")?
        .as_u64()
        .filter(|puerto| PUERTOS.contains(puerto))
}

/// `puerto_vigente(ident, …)`: el que `ident` tiene ahora en el registro, si tiene alguno.
#[must_use]
pub fn vigente(rutas: &RutasBrida, ident: &str) -> Option<u16> {
    de_entrada(leer(rutas).get(ident)).and_then(|puerto| u16::try_from(puerto).ok())
}

/// `_guardados(registro, salvo)`: los puertos que ya tienen los demás modelos, estén o no en el
/// catálogo. Ninguno se da a otro.
#[must_use]
pub fn guardados(registro: &Map<String, Value>, salvo: Option<&str>) -> BTreeSet<u64> {
    registro
        .iter()
        .filter(|(otro, _)| salvo != Some(otro.as_str()))
        .filter_map(|(_, entrada)| de_entrada(Some(entrada)))
        .collect()
}

/// `con_puertos_vigentes(catalogo)`: el servidor compartido de cada modelo como está en el registro,
/// que manda sobre la copia del catálogo.
pub fn poner_vigentes(rutas: &RutasBrida, catalogo: &mut Map<String, Value>) {
    for (ident, entrada) in leer(rutas) {
        let compartido = catalogo
            .get_mut(&ident)
            .and_then(|spec| spec.get_mut("compartido"))
            .and_then(Value::as_object_mut)
            .filter(|compartido| !compartido.is_empty());
        if let (Some(compartido), Value::Object(vigente)) = (compartido, &entrada)
            && de_entrada(Some(&entrada)).is_some()
        {
            compartido.extend(vigente.clone());
        }
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn mapa(valor: Value) -> Map<String, Value> {
        serde_json::from_value(valor).expect("objeto")
    }

    /// launchd deja pasar diez segundos entre dos arranques del mismo servicio: hasta que se ve vivo, llevar parado tres
    /// no dice que se haya cerrado.
    #[test]
    fn un_servicio_que_aun_no_arranco_no_se_da_por_cerrado() {
        let cuantos = |arranque: &mut Arranque| {
            (1..100)
                .find(|_| arranque.anotar(EnLaunchd::Parado))
                .expect("se da por cerrado")
        };
        assert_eq!(cuantos(&mut Arranque::default()), SIN_ARRANCAR_S);
        let mut visto = Arranque::default();
        assert!(!visto.anotar(EnLaunchd::Vivo(1)));
        assert!(!visto.anotar(EnLaunchd::Parado));
        assert!(!visto.anotar(EnLaunchd::SinRespuesta));
        assert_eq!(cuantos(&mut visto), PARADO_S);
        assert!(!Arranque::default().anotar(EnLaunchd::Desconocido));
    }

    #[test]
    fn el_registro_manda_sobre_la_copia_del_catalogo() {
        let tmp = TempDir::nuevo("puertos");
        let rutas = rutas_prueba(&tmp.ruta);
        let registro = json!({"m1": {"puerto": 8811, "servicio": "s", "puerto_fijo": false},
                              "sin-servicio": {"puerto": 8812}, "otro": {"puerto": 8813}, "roto": {"puerto": "x"}});
        util::guardar_json(Path::new(&rutas.servicios()), &registro, None).expect("registro");
        let mut catalogo = mapa(
            json!({"m1": {"compartido": {"puerto": 8810}, "motor": "mlx"},
                                       "sin-servicio": {"motor": "mlx"}, "roto": {"compartido": {"puerto": 8814}}}),
        );
        poner_vigentes(&rutas, &mut catalogo);
        assert_eq!(catalogo["m1"]["compartido"], registro["m1"]);
        assert_eq!(catalogo["sin-servicio"], json!({"motor": "mlx"}));
        assert_eq!(catalogo["roto"]["compartido"]["puerto"], 8814);
        assert!(!catalogo.contains_key("otro"));
        assert_eq!(
            (vigente(&rutas, "m1"), vigente(&rutas, "roto")),
            (Some(8811), None)
        );
        assert_eq!(
            guardados(&leer(&rutas), Some("m1")),
            BTreeSet::from([8812, 8813])
        );
    }

    #[test]
    fn un_puerto_recien_cerrado_esta_libre_y_uno_que_escucha_no() {
        use std::io::Read as _;
        for anfitrion in [Ipv4Addr::LOCALHOST, Ipv4Addr::UNSPECIFIED] {
            let oyente = TcpListener::bind((anfitrion, 0)).expect("oyente");
            let puerto = oyente.local_addr().expect("dirección").port();
            assert!(ocupado(puerto), "alguien escucha en {anfitrion}");
            // `ocupado` pudo dejar una conexión en la cola: se aceptan todas hasta la del cliente.
            let mut cliente = TcpStream::connect((Ipv4Addr::LOCALHOST, puerto)).expect("cliente");
            let suya = cliente.local_addr().expect("origen");
            while oyente.accept().expect("conexión").1 != suya {}
            // El servidor cierra antes: su puerto queda en TIME_WAIT.
            assert_eq!(cliente.read(&mut [0]).expect("cierre"), 0);
            drop((cliente, oyente));
            assert!(!se_abre_sin_reutilizar(puerto), "sigue en TIME_WAIT");
            // Un proceso que otra prueba lance justo ahora hereda el oyente hasta que ejecuta su programa.
            let libre = (0..40).any(|_| {
                std::thread::sleep(Duration::from_millis(50));
                !ocupado(puerto)
            });
            assert!(libre, "nadie lo usa ya");
        }
    }

    #[test]
    fn el_identificador_sigue_la_expresion_del_original() {
        assert!(ident_valido("Qwen4-35b_a3b.mlx") && ident_valido(&"a".repeat(80)));
        for malo in ["", "-qwen", "qwen/4", &"a".repeat(81)] {
            assert!(!ident_valido(malo), "{malo}");
        }
    }

    #[test]
    fn reconoce_a_quien_escucha_en_loopback_y_en_todas_las_interfaces() {
        let yo = i64::from(std::process::id());
        for anfitrion in [Ipv4Addr::LOCALHOST, Ipv4Addr::UNSPECIFIED] {
            let oyente = TcpListener::bind((anfitrion, 0)).expect("oyente");
            let puerto = oyente.local_addr().expect("dirección").port();
            assert_eq!(libproc::oyentes(puerto), Ok(vec![yo]));
            assert_eq!(libproc::escucha_el_proceso(puerto, yo), Ok(true));
            assert_eq!(libproc::escucha_el_proceso(puerto, yo + 999_999), Ok(false));
            drop(oyente);
            assert_eq!(libproc::oyentes(puerto), Ok(Vec::new()));
            assert_eq!(libproc::escucha_el_proceso(puerto, yo), Ok(false));
        }
    }

    #[test]
    fn sin_registro_no_cambia_nada() {
        let tmp = TempDir::nuevo("puertos-vacio");
        let rutas = rutas_prueba(&tmp.ruta);
        let mut catalogo = mapa(json!({"m1": {"compartido": {"puerto": 8810}}}));
        poner_vigentes(&rutas, &mut catalogo);
        assert_eq!(catalogo["m1"]["compartido"]["puerto"], 8810);
        drop(turno(&rutas).expect("turno"));
    }
}
