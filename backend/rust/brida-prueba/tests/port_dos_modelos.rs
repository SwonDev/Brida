//! Concurrencia de modelos dedicados y cierre SSE a través del HTTP público del gestor.
#![expect(
    clippy::expect_used,
    reason = "Los fallos del arnés de integración deben detener la prueba con su contexto."
)]

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

static PRUEBA_HTTP: Mutex<()> = Mutex::new(());
static SECUENCIA_TEMPORAL: AtomicUsize = AtomicUsize::new(0);

fn bloquear_http() -> MutexGuard<'static, ()> {
    PRUEBA_HTTP
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

#[derive(Default)]
struct Medida {
    ahora: AtomicUsize,
    maximo: AtomicUsize,
}

struct BackendFalso {
    puerto: u16,
    parar: Arc<AtomicBool>,
    hilo: Option<JoinHandle<()>>,
}

impl BackendFalso {
    fn iniciar(modelo: &'static str, medida: Arc<Medida>) -> Self {
        let oyente = TcpListener::bind("127.0.0.1:0").expect("puerto falso disponible");
        oyente.set_nonblocking(true).expect("oyente no bloqueante");
        let puerto = oyente.local_addr().expect("dirección falsa").port();
        let parar = Arc::new(AtomicBool::new(false));
        let parar_hilo = Arc::clone(&parar);
        let hilo = thread::spawn(move || {
            while !parar_hilo.load(Ordering::SeqCst) {
                match oyente.accept() {
                    Ok((conexion, _)) => {
                        conexion
                            .set_nonblocking(false)
                            .expect("socket aceptado bloqueante");
                        let medida = Arc::clone(&medida);
                        thread::spawn(move || responder(conexion, modelo, &medida));
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(_) => break,
                }
            }
        });
        Self {
            puerto,
            parar,
            hilo: Some(hilo),
        }
    }
}

impl Drop for BackendFalso {
    fn drop(&mut self) {
        self.parar.store(true, Ordering::SeqCst);
        if let Some(hilo) = self.hilo.take() {
            let _ = hilo.join();
        }
    }
}

fn responder(mut conexion: TcpStream, modelo: &str, medida: &Medida) {
    let Ok(clon) = conexion.try_clone() else {
        return;
    };
    let mut lector = BufReader::new(clon);
    let mut primera = String::new();
    if lector.read_line(&mut primera).is_err() || primera.is_empty() {
        return;
    }
    let ruta = primera
        .split_whitespace()
        .nth(1)
        .unwrap_or_default()
        .to_owned();
    let mut largo = 0usize;
    loop {
        let mut linea = String::new();
        let Ok(leidos) = lector.read_line(&mut linea) else {
            return;
        };
        if leidos == 0 || linea == "\r\n" {
            break;
        }
        if let Some((nombre, valor)) = linea.split_once(':')
            && nombre.eq_ignore_ascii_case("content-length")
        {
            let Ok(valor) = valor.trim().parse() else {
                return;
            };
            largo = valor;
        }
    }
    let mut entrada = vec![0; largo];
    if lector.read_exact(&mut entrada).is_err() {
        return;
    }
    let modelo_pedido = serde_json::from_slice::<Value>(&entrada)
        .ok()
        .and_then(|pedido| pedido["model"].as_str().map(str::to_owned))
        .unwrap_or_else(|| modelo.to_owned());
    let cuerpo = if ruta == "/health" {
        br#"{"status":"ok"}"#.to_vec()
    } else if ruta == "/v1/models" {
        json!({"data": [{"id": modelo}]}).to_string().into_bytes()
    } else {
        let en_curso = medida.ahora.fetch_add(1, Ordering::SeqCst) + 1;
        medida.maximo.fetch_max(en_curso, Ordering::SeqCst);
        // Espera al otro chat, que en un Mac lento tarda en llegar; si no llega, es que no conviven.
        let fin = Instant::now() + Duration::from_secs(3);
        while medida.maximo.load(Ordering::SeqCst) < 2 && Instant::now() < fin {
            thread::sleep(Duration::from_millis(5));
        }
        thread::sleep(Duration::from_millis(50));
        medida.ahora.fetch_sub(1, Ordering::SeqCst);
        json!({"modelo": modelo_pedido}).to_string().into_bytes()
    };
    let respuesta = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        cuerpo.len()
    );
    let _ = conexion.write_all(respuesta.as_bytes());
    let _ = conexion.write_all(&cuerpo);
}

struct Temporal(PathBuf);

impl Temporal {
    fn nuevo() -> Self {
        loop {
            let secuencia = SECUENCIA_TEMPORAL.fetch_add(1, Ordering::Relaxed);
            let ruta = std::env::temp_dir()
                .join(format!("modelo-local-{}-{secuencia}", std::process::id()));
            match std::fs::create_dir(&ruta) {
                Ok(()) => return Self(ruta),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(error) => panic!("raíz temporal: {error}"),
            }
        }
    }

    fn home(&self) -> PathBuf {
        self.0.join("home")
    }

    fn prueba(&self) -> PathBuf {
        self.0
            .join("tmp/brida/pruebas-gestor/aislados")
            .join(std::process::id().to_string())
    }
}

impl Drop for Temporal {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct GestorFalso {
    hijo: Child,
    puerto: u16,
}

impl GestorFalso {
    fn iniciar(temporal: &Temporal, modelos: &Value) -> Self {
        let home = temporal.home();
        let tmp = temporal.0.join("tmp");
        let bin = temporal.0.join("bin");
        let brida_tmp = tmp.join("brida");
        let puerto_lock = temporal.0.join("port-locks");
        let prueba = brida_tmp
            .join("pruebas-gestor/aislados")
            .join(std::process::id().to_string());
        std::fs::create_dir_all(home.join(".minimax")).expect("catálogo temporal");
        std::fs::create_dir_all(&tmp).expect("TMPDIR temporal");
        std::fs::create_dir_all(&bin).expect("PATH temporal");
        std::fs::create_dir_all(&prueba).expect("carpeta aislada del gestor");
        std::fs::create_dir_all(&puerto_lock).expect("cerrojo temporal de puertos");
        let catalogo = modelos.to_string();
        std::fs::write(home.join(".minimax/modelos-locales.json"), &catalogo)
            .expect("catálogo temporal");
        std::fs::write(prueba.join("catalogo.json"), catalogo).expect("catálogo de dobles");
        let sysctl = bin.join("sysctl");
        std::fs::write(
            &sysctl,
            // Solo se apunta la RAM: el chip se pregunta una vez, al hacer el perfil del Mac.
            "#!/bin/sh\ncase \"$*\" in *hw.memsize*) printf 'lectura\\n' >> \"$GESTOR_PRUEBA/sysctl-llamadas\";; esac\nprintf '137438953472\\n'\n",
        )
        .expect("doble sysctl");
        std::fs::set_permissions(&sysctl, std::fs::Permissions::from_mode(0o755))
            .expect("permisos del doble");
        let lsof = bin.join("lsof");
        std::fs::write(&lsof, "#!/bin/sh\nexit 0\n").expect("doble lsof vacío");
        std::fs::set_permissions(&lsof, std::fs::Permissions::from_mode(0o755))
            .expect("permisos del doble lsof");

        let base = reservar_base_puertos();
        let puerto = base + 5;
        let backend = base;
        let puerto_texto = puerto.to_string();
        let backend_texto = backend.to_string();
        let socket = temporal.0.join("gestor.sock");
        let raiz_backend = Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("rust")
            .parent()
            .expect("backend");
        let mut hijo = Command::new(env!("CARGO_BIN_EXE_brida-prueba"))
            .args([
                "gestor-http",
                "--instancia",
                "mcode",
                "--puerto",
                &puerto_texto,
                "--backend",
                &backend_texto,
                "--socket",
            ])
            .arg(socket)
            .env_clear()
            .env("HOME", &home)
            .env("TMPDIR", &tmp)
            .env("BRIDA_TMP", &brida_tmp)
            .env("BRIDA_PUERTO_LOCK_DIR", &puerto_lock)
            .env("GESTOR_PRUEBA", &prueba)
            .env("PATH", format!("{}:/usr/bin:/bin", bin.display()))
            .env("GESTOR_PUERTOS_PRUEBA_BASE", base.to_string())
            .env("GESTOR_PUERTOS_PRUEBA_BLOQUES", "3")
            .env("PYTHONPATH", raiz_backend)
            .stdout(Stdio::null())
            .stderr(Stdio::inherit())
            .spawn()
            .expect("gestor HTTP falso");
        esperar_gestor(&mut hijo, puerto);
        Self { hijo, puerto }
    }
}

impl Drop for GestorFalso {
    fn drop(&mut self) {
        let _ = self.hijo.kill();
        let _ = self.hijo.wait();
    }
}

fn esperar_gestor(hijo: &mut Child, puerto: u16) {
    let fin = Instant::now() + Duration::from_secs(8);
    while Instant::now() < fin {
        assert!(
            hijo.try_wait().expect("estado del gestor").is_none(),
            "el gestor falso terminó al iniciar"
        );
        if let Ok(mut conexion) = TcpStream::connect(("127.0.0.1", puerto)) {
            conexion
                .set_read_timeout(Some(Duration::from_secs(1)))
                .expect("timeout HTTP");
            conexion
                .write_all(b"GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
                .expect("petición de salud");
            let mut respuesta = String::new();
            if BufReader::new(conexion)
                .read_to_string(&mut respuesta)
                .is_ok()
                && respuesta.starts_with("HTTP/1.1 200")
            {
                return;
            }
        }
        thread::sleep(Duration::from_millis(25));
    }
    panic!("el gestor falso no abrió el puerto");
}

fn reservar_base_puertos() -> u16 {
    const CANDIDATOS: u16 = 2_000;
    let puerto_efimero = TcpListener::bind(("127.0.0.1", 0))
        .expect("el kernel asigna un puerto efímero de semilla")
        .local_addr()
        .expect("puerto de semilla")
        .port();
    let primero = u16::try_from(usize::from(puerto_efimero) % usize::from(CANDIDATOS))
        .expect("semilla dentro de la franja")
        % CANDIDATOS;
    reservar_base_puertos_desde(primero)
}

fn reservar_base_puertos_desde(primero: u16) -> u16 {
    const INICIO: u16 = 30_000;
    const CANDIDATOS: u16 = 2_000;
    let primero = primero % CANDIDATOS;
    for paso in 0..CANDIDATOS {
        let indice = (primero + paso) % CANDIDATOS;
        let base = INICIO + indice * 10;
        let gestor = base + 5;
        let Ok(reserva_base) = TcpListener::bind(("127.0.0.1", base)) else {
            continue;
        };
        let Ok(reserva_gestor) = TcpListener::bind(("127.0.0.1", gestor)) else {
            continue;
        };
        drop(reserva_gestor);
        drop(reserva_base);
        return base;
    }
    panic!("no hay bloque libre para los puertos del gestor de prueba");
}

#[derive(Clone, Copy)]
enum TipoChat {
    Normal,
    Stream,
}

fn pedir_chat(puerto: u16, modelo: &str, tipo: TipoChat) -> Vec<u8> {
    let mut conexion = TcpStream::connect(("127.0.0.1", puerto)).expect("conexión HTTP local");
    conexion
        .set_read_timeout(Some(Duration::from_secs(20)))
        .expect("timeout HTTP local");
    let cuerpo = json!({
        "model": modelo,
        "stream": matches!(tipo, TipoChat::Stream),
        "messages": [{"role": "user", "content": "x"}]
    })
    .to_string();
    let peticion = format!(
        "POST /v1/chat/completions HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
        cuerpo.len(),
        cuerpo
    );
    conexion.write_all(peticion.as_bytes()).expect("chat HTTP");
    let mut respuesta = Vec::new();
    conexion
        .read_to_end(&mut respuesta)
        .expect("respuesta HTTP");
    respuesta
}

fn solape(
    medida: &Medida,
    gestor: &GestorFalso,
    primero: &'static str,
    segundo: &'static str,
) -> usize {
    medida.maximo.store(0, Ordering::SeqCst);
    let puerto = gestor.puerto;
    let a = thread::spawn(move || pedir_chat(puerto, primero, TipoChat::Normal));
    let fin = Instant::now() + Duration::from_secs(4);
    while medida.ahora.load(Ordering::SeqCst) == 0 && Instant::now() < fin {
        thread::sleep(Duration::from_millis(5));
    }
    assert_eq!(
        medida.ahora.load(Ordering::SeqCst),
        1,
        "el primer doble no recibió el chat"
    );
    let b = thread::spawn(move || pedir_chat(puerto, segundo, TipoChat::Normal));
    let respuesta_a = a.join().expect("petición A");
    let respuesta_b = b.join().expect("petición B");
    assert!(
        respuesta_a
            .windows(primero.len())
            .any(|ventana| ventana == primero.as_bytes()),
        "el primer modelo no recibió su petición"
    );
    assert!(
        respuesta_b
            .windows(segundo.len())
            .any(|ventana| ventana == segundo.as_bytes()),
        "el segundo modelo no recibió su petición"
    );
    medida.maximo.load(Ordering::SeqCst)
}

fn iniciar_servicios() -> (Temporal, Arc<Medida>, Vec<BackendFalso>, GestorFalso) {
    let temporal = Temporal::nuevo();
    let medida = Arc::new(Medida::default());
    let glimmer = BackendFalso::iniciar("glimmer-falso", Arc::clone(&medida));
    let ista = BackendFalso::iniciar("ista-falso", Arc::clone(&medida));
    let mistral = BackendFalso::iniciar("mistral-falso", Arc::clone(&medida));
    let modelos = json!({
        "glimmer-falso": {"motor":"externo", "compartido":{"puerto":glimmer.puerto}, "contexto":4096, "pesos_gib":15.0, "medir":false},
        "ista-falso": {"motor":"externo", "compartido":{"puerto":ista.puerto}, "contexto":4096, "pesos_gib":15.0, "medir":false},
        "mistral-falso": {"motor":"externo", "compartido":{"puerto":mistral.puerto}, "contexto":4096, "pesos_gib":110.0, "medir":false},
        "catalogo-malformado": {"motor":"externo", "ruta":"/pesos/glimmer-falso", "compartido":{"puerto":glimmer.puerto}, "contexto":4096, "pesos_gib":15.0, "medir":false, "limites_memoria":[]},
        "externo-sin-puerto": {"motor":"externo", "compartido":{}, "contexto":4096, "pesos_gib":15.0, "medir":false}
    });
    let gestor = GestorFalso::iniciar(&temporal, &modelos);
    (temporal, medida, vec![glimmer, ista, mistral], gestor)
}

#[test]
fn los_dedicados_compatibles_conviven_y_mistral_espera() {
    let _serie = bloquear_http();
    let (_temporal, medida, _backends, gestor) = iniciar_servicios();
    assert_eq!(solape(&medida, &gestor, "glimmer-falso", "ista-falso"), 2);
    assert_eq!(
        solape(&medida, &gestor, "glimmer-falso", "mistral-falso"),
        1
    );
}

#[test]
fn catalogo_malformado_no_admite_convivencia() {
    let _serie = bloquear_http();
    let (_temporal, medida, _backends, gestor) = iniciar_servicios();
    assert_eq!(
        solape(&medida, &gestor, "glimmer-falso", "catalogo-malformado"),
        1
    );
}

/// El modelo se espera en un puerto y, al arrancar, el registro dice otro: la petición que ya
/// esperaba lo sigue y la siguiente lo encuentra a la primera, aunque el catálogo no se rehaga.
#[test]
fn la_peticion_sigue_al_modelo_que_cambia_de_puerto() {
    let _serie = bloquear_http();
    let temporal = Temporal::nuevo();
    let movido = BackendFalso::iniciar("movido-falso", Arc::new(Medida::default()));
    let anterior = TcpListener::bind("127.0.0.1:0")
        .expect("puerto anterior")
        .local_addr()
        .expect("dirección anterior")
        .port();
    let modelos = json!({"movido-falso": {"motor": "llamacpp", "compartido": {"puerto": anterior},
                                           "espera_s": 4, "contexto": 4096, "pesos_gib": 15.0}});
    let gestor = GestorFalso::iniciar(&temporal, &modelos);
    let puerto = gestor.puerto;
    let espera = thread::spawn(move || pedir_chat(puerto, "movido-falso", TipoChat::Normal));
    thread::sleep(Duration::from_millis(1_200));
    assert!(!espera.is_finished(), "nadie escucha en el puerto anterior");
    let registro = json!({"movido-falso": {"puerto": movido.puerto, "puerto_fijo": false}});
    std::fs::write(
        temporal.prueba().join("servicios.json"),
        registro.to_string(),
    )
    .expect("registro de puertos");
    for respuesta in [
        espera.join().expect("petición que esperaba"),
        pedir_chat(puerto, "movido-falso", TipoChat::Normal),
    ] {
        assert!(
            respuesta.starts_with(b"HTTP/1.1 200"),
            "{}",
            String::from_utf8_lossy(&respuesta)
        );
    }
}

/// En el puerto del modelo contesta otro programa: se dice y no le llega lo que escribe la persona.
#[test]
fn a_un_programa_ajeno_no_se_le_manda_nada() {
    let _serie = bloquear_http();
    let temporal = Temporal::nuevo();
    let medida = Arc::new(Medida::default());
    let ajeno = BackendFalso::iniciar("otro-programa", Arc::clone(&medida));
    let modelos = json!({"propio-falso": {"motor": "llamacpp", "compartido": {"puerto": ajeno.puerto},
                                           "espera_s": 4, "contexto": 4096, "pesos_gib": 15.0}});
    let gestor = GestorFalso::iniciar(&temporal, &modelos);
    let respuesta = pedir_chat(gestor.puerto, "propio-falso", TipoChat::Normal);
    let texto = String::from_utf8_lossy(&respuesta);
    assert!(texto.starts_with("HTTP/1.1 503"), "{texto}");
    assert!(texto.contains("otro programa"), "{texto}");
    assert_eq!(medida.maximo.load(Ordering::SeqCst), 0, "le llegó el chat");
}

#[test]
fn el_error_sse_cierra_el_chunked() {
    let _serie = bloquear_http();
    let (_temporal, _medida, _backends, gestor) = iniciar_servicios();
    let respuesta = pedir_chat(gestor.puerto, "externo-sin-puerto", TipoChat::Stream);
    assert!(respuesta.starts_with(b"HTTP/1.1 200"), "{respuesta:?}");
    assert!(respuesta.windows(12).any(|v| v == b"data: [DONE]"));
    assert!(
        respuesta.ends_with(b"0\r\n\r\n"),
        "chunked sin terminar: {}",
        String::from_utf8_lossy(&respuesta)
    );
}

#[test]
fn el_arnes_recupera_un_cerrojo_http_envenenado() {
    let fallo = catch_unwind(AssertUnwindSafe(|| {
        let _serie = bloquear_http();
        panic!("veneno intencional del cerrojo de prueba");
    }));
    assert!(fallo.is_err(), "la prueba debe envenenar el cerrojo");
    drop(bloquear_http());
}

#[test]
fn ram_gib_se_lee_una_vez_por_instancia() {
    let _serie = bloquear_http();
    let (temporal, _medida, _backends, gestor) = iniciar_servicios();
    let primera = pedir_chat(gestor.puerto, "glimmer-falso", TipoChat::Normal);
    assert!(primera.starts_with(b"HTTP/1.1 200"), "{primera:?}");
    let llamadas = temporal.prueba().join("sysctl-llamadas");
    let una = std::fs::read_to_string(&llamadas).expect("sysctl medido tras la primera petición");
    assert_eq!(una.lines().count(), 1, "una lectura en la primera petición");

    let segunda = pedir_chat(gestor.puerto, "ista-falso", TipoChat::Normal);
    assert!(segunda.starts_with(b"HTTP/1.1 200"), "{segunda:?}");
    let dos = std::fs::read_to_string(&llamadas).expect("sysctl medido tras la segunda petición");
    assert_eq!(dos.lines().count(), 1, "la RAM debe estar cacheada");
}

#[test]
fn el_arnes_elige_un_bloque_de_puertos_disponible() {
    let base = reservar_base_puertos();
    let gestor = base.checked_add(5).expect("puerto de gestor representable");
    let _backend = TcpListener::bind(("127.0.0.1", base)).expect("puerto backend disponible");
    let _gestor = TcpListener::bind(("127.0.0.1", gestor)).expect("puerto gestor disponible");
}

#[test]
fn el_arnes_saltea_un_bloque_ocupado() {
    let _ocupado = TcpListener::bind(("127.0.0.1", 30_000)).expect("ocupa el primer candidato");
    let base = reservar_base_puertos_desde(0);
    assert_ne!(base, 30_000, "el bloque ocupado no se debe devolver");
    let _backend = TcpListener::bind(("127.0.0.1", base)).expect("backend disponible");
    let _gestor = TcpListener::bind(("127.0.0.1", base + 5)).expect("gestor disponible");
}
