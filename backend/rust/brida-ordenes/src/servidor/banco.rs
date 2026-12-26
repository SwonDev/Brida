//! Banco de pruebas del gestor: uno de verdad por HTTP en una carpeta temporal y motores simulados.

use std::collections::BTreeMap;
use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt as _;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use brida_nucleo::{Entorno, RutasBrida};
use serde_json::{Map, Value, json};

use super::atender::atender;
use super::gestor::{Gestor, Hermana, Instancia};
use super::http::{self, Protocolo};
use super::importar::Gracia;

/// Las rutas por las que un programa pide una respuesta.
pub(super) const RUTAS: [&str; 4] = [
    "/v1/chat/completions",
    "/v1/completions",
    "/v1/responses",
    "/v1/messages",
];

/// Un gestor con su carpeta, que se borra al acabar.
pub(super) struct Banco {
    pub(super) gestor: Arc<Gestor>,
    carpeta: PathBuf,
}

impl Drop for Banco {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.carpeta);
    }
}

impl Banco {
    pub(super) fn nuevo(catalogo: &Value, hermanas: Vec<Hermana>) -> Self {
        static SIGUIENTE: AtomicU32 = AtomicU32::new(0);
        let numero = SIGUIENTE.fetch_add(1, Ordering::Relaxed);
        let base = std::env::var_os("BRIDA_TMP").map_or_else(std::env::temp_dir, PathBuf::from);
        let carpeta = base.join(format!("banco-{}-{numero}", std::process::id()));
        let (home, prueba) = (carpeta.join("home"), carpeta.join("pruebas-gestor/p"));
        for ruta in [home.join(".minimax"), prueba.join("datos")] {
            std::fs::create_dir_all(ruta).expect("carpeta del banco");
        }
        // Un `lsof` que no contesta, como con el Mac apretado: nada del gestor puede depender de él.
        let lsof = prueba.join("lsof-colgado");
        std::fs::write(&lsof, "#!/bin/sh\nexec /bin/sleep 30\n").expect("lsof del banco");
        std::fs::set_permissions(&lsof, std::fs::Permissions::from_mode(0o755)).expect("permiso");
        let archivo = home.join(".minimax/modelos-locales.json");
        std::fs::write(archivo, catalogo.to_string()).expect("catálogo del banco");
        let texto = |ruta: &std::path::Path| ruta.to_string_lossy().into_owned();
        let variables = [
            ("HOME", texto(&home)),
            ("BRIDA_TMP", texto(&carpeta)),
            ("GESTOR_PRUEBA", texto(&prueba)),
            ("GESTOR_PRUEBA_RAIZ", texto(&prueba.join("datos"))),
            ("BRIDA_IDIOMA_ORDEN", "es".to_owned()),
            ("BRIDA_LSOF_PRUEBA", texto(&lsof)),
        ];
        let variables = BTreeMap::from(variables.map(|(nombre, valor)| (nombre.to_owned(), valor)));
        let entorno = Entorno::nuevo(variables, texto(&home));
        let rutas = RutasBrida::resolver(&entorno).expect("rutas del banco");
        let gestor = gestor_de(&rutas, &home, "mcode", hermanas);
        Self { gestor, carpeta }
    }

    /// El gestor de otro programa del mismo Mac: la misma casa y los mismos cerrojos.
    pub(super) fn otro_gestor(&self, nombre: &'static str) -> Arc<Gestor> {
        gestor_de(self.gestor.rutas(), self.gestor.home(), nombre, Vec::new())
    }

    /// Lo que el gestor ha dejado en su registro.
    pub(super) fn registro(&self) -> String {
        std::fs::read_to_string(self.gestor.registro().archivo).unwrap_or_default()
    }

    /// Lo pone a escuchar, como otro programa del Mac.
    pub(super) fn escuchar(&self, nombre: &str) -> Hermana {
        escuchar(&self.gestor, nombre)
    }
}

/// El gestor de `nombre` en esa casa.
fn gestor_de(
    rutas: &RutasBrida,
    home: &std::path::Path,
    nombre: &'static str,
    hermanas: Vec<Hermana>,
) -> Arc<Gestor> {
    let instancia = Instancia {
        nombre,
        registro: home.join(".minimax/mcode-servidor.log"),
        registro_backend: home.join(".minimax/mcode-backend.log"),
        puerto_backend: 1,
        ajustes: Map::new(),
        hermanas,
    };
    let gracia = Gracia {
        ttl: json!(300),
        segundos: 300.0,
        sin_envoltorio: 300.0,
    };
    Arc::new(Gestor::nuevo(rutas, home, instancia, gracia).expect("gestor del banco"))
}

/// Pone a escuchar un gestor, como otro programa del Mac.
pub(super) fn escuchar(gestor: &Arc<Gestor>, nombre: &str) -> Hermana {
    let gestor = Arc::clone(gestor);
    let puerto = atender_en(move |flujo| {
        http::conexion(&flujo, Protocolo::Http11, &["GET", "POST"], &|p, l, r| {
            atender(&gestor, (p, l), r)
        });
    });
    Hermana {
        nombre: nombre.to_owned(),
        puerto,
        backend: 1,
    }
}

/// Atiende cada conexión en su hilo; devuelve el puerto.
fn atender_en(atiende: impl Fn(TcpStream) + Clone + Send + 'static) -> u16 {
    let oyente = TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
    let puerto = oyente.local_addr().expect("dirección").port();
    std::thread::spawn(move || {
        for flujo in oyente.incoming().flatten() {
            let atiende = atiende.clone();
            std::thread::spawn(move || atiende(flujo));
        }
    });
    puerto
}

/// Un servidor simulado: contesta a cada `GET` tras `tarda` y a cada `POST` tras `piensa`, y apunta los `POST`.
pub(super) struct Motor {
    pub(super) puerto: u16,
    pub(super) respondiendo: Arc<AtomicUsize>,
    pub(super) pedidas: Arc<Mutex<Vec<String>>>,
}

/// Cómo contesta un [`Motor`].
#[derive(Clone)]
pub(super) struct Contesta {
    pub(super) tarda: Duration,
    /// Hasta cuándo tarda; después contesta enseguida.
    pub(super) tarda_hasta: Option<Instant>,
    pub(super) piensa: Duration,
    /// Desde cuándo tarda; antes contesta enseguida.
    pub(super) tarda_desde: Option<Instant>,
    /// El cuerpo de `/health` y de `/v1/models`. No tiene `/slots`, como la mayoría de los motores.
    pub(super) salud: Value,
    /// Lo que dice a un `POST`.
    pub(super) al_post: (u16, Value),
}

impl Contesta {
    /// El servidor de `ident`, que tarda `piensa` en responder.
    pub(super) fn modelo(ident: &str, piensa: Duration) -> Self {
        Self {
            tarda: Duration::ZERO,
            tarda_hasta: None,
            tarda_desde: None,
            piensa,
            salud: json!({"status": "ok", "data": [{"id": ident}]}),
            al_post: (200, json!({"de": ident})),
        }
    }
}

impl Motor {
    pub(super) fn nuevo(contesta: Contesta) -> Self {
        let respondiendo = Arc::new(AtomicUsize::new(0));
        let pedidas = Arc::new(Mutex::new(Vec::new()));
        let (activas, apuntadas) = (Arc::clone(&respondiendo), Arc::clone(&pedidas));
        let puerto = atender_en(move |mut flujo| {
            let Some((ruta, es_post)) = leer_peticion(&flujo) else {
                return;
            };
            let (codigo, cuerpo) = if es_post {
                apuntadas.lock().expect("apuntadas").push(ruta);
                activas.fetch_add(1, Ordering::SeqCst);
                std::thread::sleep(contesta.piensa);
                activas.fetch_sub(1, Ordering::SeqCst);
                contesta.al_post.clone()
            } else {
                if contesta.tarda_hasta.is_none_or(|fin| Instant::now() < fin)
                    && contesta
                        .tarda_desde
                        .is_none_or(|desde| Instant::now() >= desde)
                {
                    std::thread::sleep(contesta.tarda);
                }
                if ruta == "/slots" {
                    (404, json!({}))
                } else {
                    (200, contesta.salud.clone())
                }
            };
            let cuerpo = cuerpo.to_string();
            let _ = write!(
                flujo,
                "HTTP/1.1 {codigo} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{cuerpo}",
                cuerpo.len()
            );
        });
        Self {
            puerto,
            respondiendo,
            pedidas,
        }
    }

    pub(super) fn esperar_a_que_responda(&self) {
        hasta(|| self.respondiendo.load(Ordering::SeqCst) > 0);
    }
}

/// La ruta de una petición y si es un `POST`, con su cuerpo ya leído.
fn leer_peticion(flujo: &TcpStream) -> Option<(String, bool)> {
    let mut lector = BufReader::new(flujo);
    let mut primera = String::new();
    lector.read_line(&mut primera).ok()?;
    let mut largo = 0;
    loop {
        let mut linea = String::new();
        lector.read_line(&mut linea).ok()?;
        let linea = linea.trim_end().to_ascii_lowercase();
        if linea.is_empty() {
            break;
        }
        if let Some(valor) = linea.strip_prefix("content-length:") {
            largo = valor.trim().parse().ok()?;
        }
    }
    lector.read_exact(&mut vec![0; largo]).ok()?;
    let mut partes = primera.split(' ');
    let es_post = partes.next()? == "POST";
    Some((partes.next()?.to_owned(), es_post))
}

/// Un `POST` a `ruta` con `cuerpo`: el código y lo que contesta.
pub(super) fn pedir(puerto: u16, ruta: &str, cuerpo: &Value) -> (u16, String) {
    let cuerpo = cuerpo.to_string();
    let mut flujo = TcpStream::connect(("127.0.0.1", puerto)).expect("conectar con el gestor");
    write!(
        flujo,
        "POST {ruta} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{cuerpo}",
        cuerpo.len()
    )
    .expect("escribir la petición");
    let mut respuesta = String::new();
    flujo
        .read_to_string(&mut respuesta)
        .expect("leer la respuesta");
    let codigo = respuesta.split(' ').nth(1).and_then(|c| c.parse().ok());
    (codigo.unwrap_or(0), respuesta)
}

/// Lo que un programa manda para pedir una respuesta de `ident`.
pub(super) fn peticion_a(ident: &str) -> Value {
    json!({"model": ident, "input": "x", "prompt": "x", "messages": [{"role": "user", "content": "x"}]})
}

/// Espera a que se cumpla `condicion`.
pub(super) fn hasta(condicion: impl Fn() -> bool) {
    let fin = Instant::now() + Duration::from_secs(20);
    while !condicion() {
        assert!(Instant::now() < fin, "no llegó a pasar");
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// Otro proceso conectado a un puerto, mientras vive.
pub(super) struct Cliente(Child);

impl Cliente {
    pub(super) fn conectado(puerto: u16) -> Self {
        let mut orden = Command::new("/usr/bin/nc");
        orden.args(["127.0.0.1", &puerto.to_string()]);
        let hijo = orden
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .spawn()
            .expect("nc");
        let cliente = Self(hijo);
        hasta(|| brida_nucleo::libproc::con_clientes(puerto));
        cliente
    }
}

impl Drop for Cliente {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
