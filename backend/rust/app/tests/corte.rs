//! El corte de `modelos-control` a la puerta, con la cadena real: el `modelos-control` del árbol, el
//! binario `brida` de esta compilación y el original al que deriva.
//!
//! Cada prueba corre en una carpeta temporal propia, con el entorno vacío salvo lo que fija: ni el
//! HOME real ni ninguna variable de la sesión llegan a los procesos.

#![expect(
    clippy::expect_used,
    reason = "las pruebas siembran la carpeta y lanzan procesos; un fallo ahí es de la prueba"
)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// Carpeta `backend` del árbol bajo prueba.
fn backend() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

struct Carpeta(PathBuf);

impl Carpeta {
    fn nueva(nombre: &str) -> Self {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let ruta = std::env::temp_dir().join(format!(
            "brida-corte-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&ruta).expect("se crea la carpeta temporal");
        Self(ruta.canonicalize().expect("la carpeta temporal existe"))
    }

    fn ruta(&self, relativa: &str) -> PathBuf {
        self.0.join(relativa)
    }

    /// Un ejecutable de shell que anota en `marca` sus argumentos y si le llegó la marca del derivado.
    fn espia(&self, relativa: &str, marca: &Path) -> PathBuf {
        let ruta = self.ruta(relativa);
        if let Some(padre) = ruta.parent() {
            fs::create_dir_all(padre).expect("se crea la carpeta del espía");
        }
        let guion = format!(
            "#!/bin/sh\necho \"$* derivado=${{BRIDA_DERIVADO:-no}}\" >> '{}'\n",
            marca.display()
        );
        fs::write(&ruta, guion).expect("se escribe el espía");
        fs::set_permissions(&ruta, fs::Permissions::from_mode(0o755))
            .expect("el espía es ejecutable");
        ruta
    }
}

impl Drop for Carpeta {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Salida {
    codigo: Option<i32>,
    stdout: String,
    /// El PID del proceso que lanzó la prueba.
    pid: u32,
}

/// Lanza `control` con `argumentos` y solo el entorno mínimo más `extra`, en su propio grupo: si la
/// cadena no acaba en 30 s (un bucle de derivaciones), se mata entera y la prueba falla.
fn lanzar(
    carpeta: &Carpeta,
    control: &Path,
    argumentos: &[&str],
    extra: &[(&str, &Path)],
) -> Salida {
    let mut orden = Command::new(control);
    orden
        .args(argumentos)
        .current_dir(&carpeta.0)
        .env_clear()
        .env("HOME", &carpeta.0)
        .env("BRIDA_TMP", &carpeta.0)
        .env("BRIDA_CONFIG_DIR", carpeta.ruta("config"))
        .env("BRIDA_DATA_ROOT", carpeta.ruta("datos"))
        .env("GESTOR_LIB", backend())
        .env("PATH", "/bin:/usr/bin")
        .env("PYTHONDONTWRITEBYTECODE", "1")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0);
    for (variable, valor) in extra {
        orden.env(variable, valor);
    }
    let mut hijo = orden.spawn().expect("modelos-control arranca");
    let pid = hijo.id();
    let inicio = Instant::now();
    while hijo.try_wait().expect("se consulta el proceso").is_none() {
        if inicio.elapsed() > Duration::from_secs(30) {
            let grupo = i32::try_from(hijo.id()).expect("el PID cabe en un i32");
            // SAFETY: killpg solo envía una señal al grupo que creó esta prueba.
            unsafe { libc::killpg(grupo, libc::SIGKILL) };
            let _ = hijo.wait();
            panic!(
                "modelos-control {argumentos:?} no acabó en 30 s: posible bucle de derivaciones"
            );
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let salida = hijo.wait_with_output().expect("se recoge la salida");
    Salida {
        codigo: salida.status.code(),
        stdout: String::from_utf8_lossy(&salida.stdout).into_owned(),
        pid,
    }
}

fn brida() -> &'static Path {
    Path::new(env!("CARGO_BIN_EXE_brida"))
}

fn control() -> PathBuf {
    backend().join("bin/modelos-control")
}

#[test]
fn la_orden_portada_la_responde_la_puerta_igual_que_python() {
    let carpeta = Carpeta::nueva("portada");
    let diario = carpeta.ruta("derivaciones");
    let rust = lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[
            ("BRIDA_PUERTA", brida()),
            ("RUST_ANYTHING_FALLBACK_LOG", &diario),
        ],
    );
    // La puerta abre su diario al arrancar; vacío, no derivó nada: respondió Rust.
    assert_eq!(fs::read_to_string(&diario).ok().as_deref(), Some(""));
    let python = lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("BRIDA_PUERTA", Path::new(""))],
    );
    assert_eq!((rust.codigo, &rust.stdout), (python.codigo, &python.stdout));
    assert_eq!(rust.codigo, Some(0));
}

#[test]
fn la_orden_no_portada_deriva_una_sola_vez() {
    let carpeta = Carpeta::nueva("derivada");
    let diario = carpeta.ruta("derivaciones");
    let rust = lanzar(
        &carpeta,
        &control(),
        &["orden-que-no-existe"],
        &[
            ("BRIDA_PUERTA", brida()),
            ("RUST_ANYTHING_FALLBACK_LOG", &diario),
        ],
    );
    // Sin la marca, el original derivado volvería a cortar a la puerta: dos líneas o un bucle.
    assert_eq!(
        fs::read_to_string(&diario).expect("la puerta escribió su diario"),
        "modelos-control orden-que-no-existe\n"
    );
    let python = lanzar(
        &carpeta,
        &control(),
        &["orden-que-no-existe"],
        &[("BRIDA_PUERTA", Path::new(""))],
    );
    assert_eq!((rust.codigo, &rust.stdout), (python.codigo, &python.stdout));
}

#[test]
fn la_ayuda_y_el_derivado_no_pasan_por_la_puerta() {
    let carpeta = Carpeta::nueva("ayuda");
    let marca = carpeta.ruta("llamadas");
    let espia = carpeta.espia("puerta", &marca);
    let ayuda = lanzar(
        &carpeta,
        &control(),
        &["--help"],
        &[("BRIDA_PUERTA", &espia)],
    );
    assert_eq!(ayuda.codigo, Some(0));
    assert!(ayuda.stdout.contains("modelos-control"));
    lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("BRIDA_PUERTA", &espia), ("BRIDA_DERIVADO", Path::new("1"))],
    );
    assert!(!marca.exists(), "la puerta no debía recibir ninguna orden");
    lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("BRIDA_PUERTA", &espia)],
    );
    assert_eq!(
        fs::read_to_string(&marca).expect("la puerta recibió la orden"),
        "modelos-control retencion derivado=no\n"
    );
}

#[test]
fn la_marca_no_llega_a_lo_que_lanza_el_derivado() {
    let carpeta = Carpeta::nueva("marca");
    let marca = carpeta.ruta("servicios");
    // `puerto rango` guarda el ajuste y lanza `modelos-servicios`.
    carpeta.espia("ordenes/modelos-servicios", &marca);
    let salida = lanzar(
        &carpeta,
        &control(),
        &["puerto", "rango", "9000", "9100"],
        &[
            ("BRIDA_PUERTA", Path::new("")),
            ("BRIDA_DERIVADO", Path::new("1")),
            ("GESTOR_BIN", &carpeta.ruta("ordenes")),
        ],
    );
    assert_eq!(salida.codigo, Some(0));
    assert_eq!(
        fs::read_to_string(&marca).expect("se lanzó modelos-servicios"),
        " derivado=no\n"
    );
}

/// `modelos-control` copiado a otra carpeta `backend`, con lo que lo arranca.
fn copia_de_control(destino: &Path) -> PathBuf {
    fs::create_dir_all(destino.join("bin")).expect("se crea la carpeta de órdenes");
    for archivo in [
        "python-control",
        "python-desarrollo.sh",
        "bin/modelos-control",
    ] {
        fs::copy(backend().join(archivo), destino.join(archivo)).expect("se copia la orden");
    }
    destino.join("bin/modelos-control")
}

#[test]
fn en_el_bundle_corta_a_contents_helpers_brida() {
    let carpeta = Carpeta::nueva("bundle");
    let marca = carpeta.ruta("llamadas");
    let copia = copia_de_control(&carpeta.ruta("Brida.app/Contents/Resources/backend"));
    carpeta.espia("Brida.app/Contents/Helpers/brida", &marca);
    lanzar(&carpeta, &copia, &["retencion", "--json"], &[]);
    assert_eq!(
        fs::read_to_string(&marca).expect("la puerta del bundle recibió la orden"),
        "modelos-control retencion --json derivado=no\n"
    );
    // La misma forma fuera de un `Contents` no es un bundle: no corta.
    let otra = copia_de_control(&carpeta.ruta("Otra/Resources/backend"));
    let ajena = carpeta.ruta("ajena");
    carpeta.espia("Otra/Helpers/brida", &ajena);
    lanzar(&carpeta, &otra, &["retencion"], &[]);
    assert!(!ajena.exists(), "solo cuenta la puerta de un bundle");
    // En el árbol de fuentes, sin `BRIDA_PUERTA`, no corta: ni a un `target/` con una compilación vieja.
    let diario = carpeta.ruta("derivaciones");
    let salida = lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("RUST_ANYTHING_FALLBACK_LOG", &diario)],
    );
    assert_eq!(salida.codigo, Some(0));
    assert!(!diario.exists(), "ninguna puerta debía arrancar");
}

#[test]
fn si_la_puerta_no_arranca_sigue_en_python() {
    let carpeta = Carpeta::nueva("rota");
    // Ejecutable pero sin formato reconocible: `execv` falla con ENOEXEC.
    let rota = carpeta.ruta("puerta");
    fs::write(&rota, [0_u8; 8]).expect("se escribe la puerta rota");
    fs::set_permissions(&rota, fs::Permissions::from_mode(0o755)).expect("es ejecutable");
    let salida = lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("BRIDA_PUERTA", &rota)],
    );
    let python = lanzar(
        &carpeta,
        &control(),
        &["retencion"],
        &[("BRIDA_PUERTA", Path::new(""))],
    );
    assert_eq!(
        (salida.codigo, &salida.stdout),
        (python.codigo, &python.stdout)
    );
    assert_eq!(salida.codigo, Some(0));
}

// El gestor de `mcode-servidor` (sin orden) corta a la puerta, y si la puerta cede, el original la
// sustituye. Ningún caso levanta un gestor de verdad: recogería el backend «huérfano» del puerto
// fijo 8791 de este Mac y ocuparía 8790. Por eso todos piden `--instancia nadie`, que sale con 2
// antes de cualquier efecto si el corte fallara, y la puerta deriva con `BRIDA_ORIGINAL` a un
// original falso.

/// Un espía que anota también su PID: tras `execv`, es el del proceso que lanzó la prueba.
fn espia_con_pid(carpeta: &Carpeta, relativa: &str, marca: &Path) -> PathBuf {
    let ruta = carpeta.ruta(relativa);
    if let Some(padre) = ruta.parent() {
        fs::create_dir_all(padre).expect("se crea la carpeta del espía");
    }
    let guion = format!(
        "#!/bin/sh\necho \"$$ $* derivado=${{BRIDA_DERIVADO:-no}}\" >> '{}'\n",
        marca.display()
    );
    fs::write(&ruta, guion).expect("se escribe el espía");
    fs::set_permissions(&ruta, fs::Permissions::from_mode(0o755)).expect("es ejecutable");
    ruta
}

fn servidor() -> PathBuf {
    backend().join("bin/mcode-servidor")
}

#[test]
fn el_gestor_corta_a_la_puerta_con_el_mismo_pid() {
    let carpeta = Carpeta::nueva("gestor");
    let marca = carpeta.ruta("llamadas");
    let espia = espia_con_pid(&carpeta, "puerta", &marca);
    let salida = lanzar(
        &carpeta,
        &servidor(),
        &["--instancia", "nadie"],
        &[("BRIDA_PUERTA", &espia)],
    );
    assert_eq!(
        fs::read_to_string(&marca).expect("la puerta recibió el gestor"),
        format!(
            "{} mcode-servidor --instancia nadie derivado=no\n",
            salida.pid
        )
    );
}

#[test]
fn las_ordenes_la_ayuda_y_el_derivado_del_gestor_no_cortan() {
    let carpeta = Carpeta::nueva("gestor-no");
    let marca = carpeta.ruta("llamadas");
    let espia = carpeta.espia("puerta", &marca);
    let mcode = servidor();
    let ayuda = lanzar(&carpeta, &mcode, &["--help"], &[("BRIDA_PUERTA", &espia)]);
    assert_eq!(ayuda.codigo, Some(0));
    assert!(ayuda.stdout.contains("mcode-servidor"));
    for orden in ["--parar", "--estado"] {
        lanzar(
            &carpeta,
            &mcode,
            &["--instancia", "nadie", orden],
            &[("BRIDA_PUERTA", &espia)],
        );
    }
    let derivado = lanzar(
        &carpeta,
        &mcode,
        &["--instancia", "nadie"],
        &[("BRIDA_PUERTA", &espia), ("BRIDA_DERIVADO", Path::new("1"))],
    );
    assert!(!marca.exists(), "la puerta no debía recibir nada");
    // El derivado sigue en Python: la instancia desconocida sale con 2.
    assert_eq!(derivado.codigo, Some(2));
}

/// Un `backend` falso para la puerta: el lanzador del original de verdad y un `mcode-servidor` que
/// solo anota su PID, sus argumentos y la marca.
fn backend_falso(carpeta: &Carpeta, marca: &Path) -> PathBuf {
    let raiz = carpeta.ruta("backend");
    let herramientas = raiz.join("rust/herramientas");
    fs::create_dir_all(&herramientas).expect("se crea el backend falso");
    fs::copy(
        backend().join("rust/herramientas/original"),
        herramientas.join("original"),
    )
    .expect("se copia el lanzador del original");
    espia_con_pid(carpeta, "backend/bin/mcode-servidor", marca);
    raiz
}

#[test]
fn el_gestor_que_cede_sustituye_a_la_puerta() {
    let carpeta = Carpeta::nueva("sustituye");
    let marca = carpeta.ruta("original");
    let raiz = backend_falso(&carpeta, &marca);
    let diario = carpeta.ruta("derivaciones");
    let entorno = [
        ("BRIDA_BACKEND", raiz.as_path()),
        ("BRIDA_ORIGINAL", Path::new("mcode-servidor")),
        ("RUST_ANYTHING_FALLBACK_LOG", diario.as_path()),
    ];
    let gestor = lanzar(
        &carpeta,
        brida(),
        &["mcode-servidor", "--instancia", "nadie"],
        &entorno,
    );
    // Una orden con su respuesta en marcha no es un demonio: sigue siendo hija de la puerta.
    let orden = lanzar(
        &carpeta,
        brida(),
        &["mcode-servidor", "--instancia", "nadie", "--estado"],
        &entorno,
    );
    let llamadas = fs::read_to_string(&marca).expect("el original falso corrió");
    let lineas: Vec<&str> = llamadas.lines().collect();
    assert_eq!(
        lineas.first().copied(),
        Some(format!("{} --instancia nadie derivado=1", gestor.pid).as_str())
    );
    let segunda = lineas.get(1).expect("la orden derivó");
    assert!(segunda.ends_with(" --instancia nadie --estado derivado=1"));
    assert!(
        !segunda.starts_with(&format!("{} ", orden.pid)),
        "la orden debía correr como hija de la puerta"
    );
    assert_eq!(
        fs::read_to_string(&diario).expect("la puerta anotó sus derivaciones"),
        "mcode-servidor --instancia nadie\nmcode-servidor --instancia nadie --estado\n"
    );
    assert_eq!(gestor.codigo, Some(0));
}

#[test]
fn la_puerta_sin_orden_explica_su_uso_en_espanol() {
    let salida = Command::new(brida())
        .env_clear()
        .env("PATH", "/bin:/usr/bin")
        .stdin(Stdio::null())
        .output()
        .expect("la puerta arranca");
    let error = String::from_utf8_lossy(&salida.stderr);
    assert_eq!(salida.status.code(), Some(2));
    assert!(error.starts_with("uso: brida <orden>"), "{error}");
    assert!(!error.contains("original <ejecutable>"), "{error}");
    assert_eq!(salida.stdout, Vec::<u8>::new());
}
