//! `mcode-servidor`: la ayuda, los errores de uso, las órdenes cliente de una instancia (`--estado`,
//! `--parar` y `--descargar`), la previsión de memoria (`--prever`, en [`prever`]) y el motor de prueba
//! (`--motor-simulado`, en [`simulado`]), la prueba sin publicar (`--probar-spec`, en [`probar`]) y el
//! servicio de un modelo (`--servir-modelo`, en [`servir`], cuando no hay que reescribir el registro de
//! puertos ni hacer sitio, igual que `--servir-imagen`), y el gestor de la instancia sin orden
//! ([`gestor`], su `Handler` en [`atender`] y su `main` en [`principal`]), que en las pruebas corre en
//! puertos de pruebas por [`gestor_de_prueba`]. `--conversion` sigue en el original, y el gestor cede
//! entero a él si algo derivaría al arrancar; entonces la puerta se sustituye por el original
//! ([`sustituye`]) para conservar el PID de launchd.

mod activas;
mod ajenos;
mod ajustes;
mod apagables;
mod arranque;
pub(crate) use ajustes::es_modo_mtplx;
mod asegurar;
mod asiento;
mod atado;
mod atender;
#[cfg(test)]
mod banco;
mod caben;
mod cancelar;
mod cerrojo_cargas;
mod chat;
mod codigo_modelo;
mod comando;
mod cuerpo;
pub(crate) mod dedicado;
mod error_json;
mod expandir;
mod gestor;
mod http;
mod huella;
mod importar;
mod liberar;
mod megakernel;
pub(crate) mod motivo;
mod oyente;
mod prever;
mod principal;
pub(crate) mod probar;
mod proxy;
mod rapid_mlx;
mod servir;
mod simulado;
#[cfg(test)]
mod sin_saber;
mod splash;
mod sushi;
mod turno;
mod usos;
mod uzu;
mod version;
mod vllm_mlx;

pub use caben::{Cabida, caben};

use std::io::Write as _;
use std::path::Path;
use std::process::ExitCode;
use std::time::Duration;

use brida_nucleo::argumentos::atender;
use brida_nucleo::puertos_gestores;

use crate::{FilaDerivable, http_local, paquete};

const AYUDA: &str = include_str!("ayudas/mcode-servidor.txt");

/// Filas de la tabla derivable de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[("mcode-servidor", None, ejecutar)];

const CONOCIDAS: &[&str] = &[
    "--instancia",
    "--prever",
    "--contextos",
    "--motor",
    "--servir-imagen",
    "--probar-spec",
    "--puerto",
    "--servir-modelo",
    "--binario",
    "--estado",
    "--parar",
    "--descargar",
    "--motor-simulado",
    "--conversion",
];
const CON_VALOR: &[&str] = &[
    "--instancia",
    "--prever",
    "--contextos",
    "--motor",
    "--servir-imagen",
    "--probar-spec",
    "--puerto",
    "--servir-modelo",
    "--binario",
    "--conversion",
];
/// Las órdenes que `main` mira antes que las de cliente, por este orden.
const PREVIAS: &[&str] = &[
    "--conversion",
    "--prever",
    "--servir-imagen",
    "--motor-simulado",
    "--probar-spec",
    "--servir-modelo",
];
/// Las órdenes cliente de una instancia.
const CLIENTE: &[&str] = &["--estado", "--parar", "--descargar"];
/// Las órdenes que el original mira antes que las de cliente y que aún responde él.
const DEL_ORIGINAL: &[&str] = &["--conversion"];

/// Una instancia por harness: su nombre, su carpeta bajo el HOME y el nombre base de sus archivos
/// (`INSTANCIAS` del original). Sus puertos están en [`puertos_gestores`].
const INSTANCIAS: &[(&str, &str, &str)] = &[
    ("mcode", ".minimax", "mcode-servidor"),
    ("omp", ".omp", "modelos-servidor"),
    ("gentle-shell", ".gentle-shell", "modelos-servidor"),
    (
        "programar",
        ".config/modelos-locales/programar",
        "modelos-servidor",
    ),
    ("dsh", ".config/modelos-locales/dsh", "modelos-servidor"),
    (
        "studio",
        ".config/modelos-locales/studio",
        "modelos-servidor",
    ),
];

fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if let Some(codigo) = atender("mcode-servidor", argumentos, AYUDA, (CONOCIDAS, CON_VALOR)) {
        return Some(ExitCode::from(codigo));
    }
    let pide = |opcion: &str| argumentos.iter().any(|a| a == opcion);
    // `main` mira estas órdenes por este orden, todas antes que las de cliente; `--conversion` sigue
    // en el original.
    let previa = PREVIAS
        .iter()
        .copied()
        .find(|o| pide(o))
        .filter(|o| *o != "--conversion");
    // Sin ninguna orden, es el gestor de la instancia.
    let orden = match previa {
        Some(orden) => Some(orden),
        None => CLIENTE.iter().copied().find(|o| pide(o)),
    };
    if previa.is_none() && DEL_ORIGINAL.iter().any(|o| pide(o)) {
        return None;
    }
    // `rutas.argumento_ajeno`: con el permiso de los discos, el original mira de quién es lo que se ejecuta.
    if std::env::var_os("BRIDA_ACCESO").is_some()
        && ["--binario", "--probar-spec"].iter().any(|o| pide(o))
    {
        return None;
    }
    let Some(rutas) = paquete::rutas("mcode-servidor") else {
        // Al importar, el original lanzaría con su traza; las órdenes cliente avisan en una línea.
        return (previa.is_none() && orden.is_some()).then_some(ExitCode::FAILURE);
    };
    let pedida = argumentos
        .iter()
        .position(|a| a == "--instancia")
        .and_then(|i| argumentos.get(i + 1).cloned())
        .or_else(|| std::env::var("MODELOS_INSTANCIA").ok())
        .unwrap_or_else(|| "mcode".to_owned());
    let Some(&(_, carpeta, base)) = INSTANCIAS.iter().find(|i| i.0 == pedida) else {
        let hay: Vec<&str> = INSTANCIAS.iter().map(|i| i.0).collect();
        let _ = writeln!(
            std::io::stderr().lock(),
            "mcode-servidor: instancia desconocida «{pedida}» (hay: {})",
            hay.join(", ")
        );
        return Some(ExitCode::from(2));
    };
    let home = crate::casa::home()?;
    let dir = home.join(carpeta);
    match previa {
        Some("--prever") => return prever::ejecutar(argumentos, &rutas, &pedida, &dir),
        Some("--motor-simulado") => {
            return simulado::ejecutar(argumentos, &rutas, (&pedida, &dir), AYUDA);
        }
        Some("--probar-spec") => {
            return probar::ejecutar(argumentos, &rutas, (&pedida, &dir), AYUDA);
        }
        Some(orden) => {
            let instancia = servir::Instancia {
                nombre: &pedida,
                carpeta: &dir,
                base,
            };
            return if orden == "--servir-imagen" {
                servir::imagen(argumentos, &rutas, &instancia, AYUDA)
            } else {
                servir::ejecutar(argumentos, &rutas, &instancia, AYUDA)
            };
        }
        None => {}
    }
    // El original crea la carpeta al importar, sea cual sea la orden.
    let _ = std::fs::create_dir_all(&dir);
    let Some(orden) = orden else {
        if !atender::sabe_cargar_el_catalogo(&rutas, &home) {
            return None;
        }
        let filas = filas_de_verdad(&home);
        let socket = dir.join(format!("{base}.sock"));
        return atender::de_verdad(&rutas, &pedida, &filas, &socket).map(ExitCode::from);
    };
    let puerto = puertos_gestores::puerto(&home, &pedida);
    let pidfile = dir.join(format!("{base}.pid"));
    let linea = match orden {
        "--estado" => peticion(puerto, ("GET", "/health"), 3).map_or_else(
            || "  el gestor no está levantado".to_owned(),
            |cuerpo| format!("  {cuerpo}"),
        ),
        "--parar" => {
            let marca = dir.join(format!("{base}.pid.parada"));
            let texto = if pedir_parada(&pidfile, &marca) {
                "  parado"
            } else {
                "  no estaba levantado"
            };
            let _ = std::fs::remove_file(&pidfile);
            let _ = std::fs::remove_file(dir.join(format!("{base}.pid.inicio")));
            texto.to_owned()
        }
        _ => peticion(puerto, ("POST", "/descargar"), 40).map_or_else(
            || "  el gestor no está levantado: no hay nada cargado por él".to_owned(),
            |cuerpo| format!("  {cuerpo}"),
        ),
    };
    let _ = writeln!(std::io::stdout().lock(), "{linea}");
    Some(ExitCode::SUCCESS)
}

/// Las filas de `INSTANCIAS` con sus puertos vigentes y su carpeta bajo `home`, para el gestor de
/// verdad.
fn filas_de_verdad(home: &Path) -> Vec<principal::Fila> {
    INSTANCIAS
        .iter()
        .filter_map(|&(nombre, carpeta, base)| {
            let (puerto, backend) = puertos_gestores::de(home, nombre)?;
            Some(principal::Fila {
                nombre: nombre.to_owned(),
                puerto,
                backend,
                carpeta: home.join(carpeta),
                base: base.to_owned(),
            })
        })
        .collect()
}

/// Si la puerta, al derivar `argv` (sin el ejecutable de la puerta), debe sustituirse por el
/// original en vez de lanzarlo como hijo: el gestor de `mcode-servidor`, sin orden, es un demonio de
/// launchd y su PID tiene que seguir siendo el que lanzó launchd. La ayuda y las opciones
/// desconocidas no llegan aquí: las responde Rust.
pub(crate) fn sustituye(argv: &[String]) -> bool {
    let Some((ejecutable, resto)) = argv.split_first() else {
        return false;
    };
    ejecutable == "mcode-servidor"
        && !resto
            .iter()
            .any(|a| PREVIAS.contains(&a.as_str()) || CLIENTE.contains(&a.as_str()))
}

/// El servidor del gestor de una instancia para el diferencial HTTP, con `--instancia <i>`,
/// `--puerto <p>`, `--backend <p>`, el puerto de su backend en lugar del fijo de la instancia, y
/// `--socket <ruta>`, el socket de sesión (en `atender::de_prueba`), que arranca con el `main` del
/// gestor ([`principal`]). No es una orden de `mcode-servidor`: lo llama `brida-prueba`.
pub(crate) fn gestor_de_prueba(argumentos: &[String]) -> u8 {
    let valor = |opcion: &str| {
        argumentos
            .iter()
            .position(|a| a == opcion)
            .and_then(|i| argumentos.get(i + 1))
    };
    let pedida = valor("--instancia").map_or("mcode", String::as_str);
    let (Some(&(nombre, ..)), Some(puerto), Some(backend), Some(socket)) = (
        INSTANCIAS.iter().find(|i| i.0 == pedida),
        valor("--puerto"),
        valor("--backend"),
        valor("--socket"),
    ) else {
        return 2;
    };
    let Some(rutas) = paquete::rutas("mcode-servidor") else {
        return 2;
    };
    let Some(home) = crate::casa::home() else {
        return 2;
    };
    let todas: Vec<_> = INSTANCIAS
        .iter()
        .map(|&(otra, carpeta, base)| (otra, home.join(carpeta), base))
        .collect();
    atender::de_prueba(&rutas, nombre, (puerto, backend, Path::new(socket)), &todas)
}

/// `pedir_parada`: deja la marca de parada pedida ANTES del TERM (si no, launchd relanzaría el
/// gestor) y le manda la señal. `false` si no había gestor al que pedírselo.
fn pedir_parada(pidfile: &Path, marca: &Path) -> bool {
    let Some(pid) = std::fs::read_to_string(pidfile)
        .ok()
        .and_then(|t| t.trim().parse::<libc::pid_t>().ok())
        .filter(|pid| *pid > 0)
    else {
        return false;
    };
    if std::fs::File::create(marca).is_err() {
        return false;
    }
    // SAFETY: `kill` solo recibe un PID positivo leído del pidfile y una señal constante.
    unsafe { libc::kill(pid, libc::SIGTERM) == 0 }
}

/// Una petición al gestor de la instancia en 127.0.0.1 (con el token del puente si lo hay, que
/// añade `http_local`). El cuerpo como texto, o `None` si no responde o no responde bien.
fn peticion(puerto: u16, (metodo, ruta): (&str, &str), segundos: u64) -> Option<String> {
    let peticion = http_local::Peticion {
        metodo,
        ruta,
        plazo: Duration::from_secs(segundos),
        cabeceras: &[],
        cuerpo: b"",
    };
    String::from_utf8(http_local::pedir(puerto, &peticion)?).ok()
}

#[cfg(test)]
mod pruebas {
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::net::TcpListener;

    use super::{filas_de_verdad, peticion, sustituye};

    /// Un servidor de una sola petición: devuelve lo que recibió (línea y cabeceras) y responde
    /// `estado` con `cuerpo`.
    fn servidor(estado: &str, cuerpo: &str) -> (u16, std::thread::JoinHandle<String>) {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let (estado, cuerpo) = (estado.to_owned(), cuerpo.to_owned());
        let hilo = std::thread::spawn(move || {
            let (mut conexion, _) = escucha.accept().expect("conexión");
            let mut lector = BufReader::new(conexion.try_clone().expect("clon"));
            let mut recibido = String::new();
            loop {
                let mut linea = String::new();
                lector.read_line(&mut linea).expect("línea");
                if linea.trim().is_empty() {
                    break;
                }
                recibido.push_str(&linea);
            }
            let respuesta = format!(
                "HTTP/1.1 {estado}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{cuerpo}",
                cuerpo.len()
            );
            conexion.write_all(respuesta.as_bytes()).expect("respuesta");
            recibido
        });
        (puerto, hilo)
    }

    #[test]
    fn lee_el_cuerpo() {
        let (puerto, hilo) = servidor("200 OK", r#"{"status": "ok"}"#);
        let cuerpo = peticion(puerto, ("GET", "/health"), 3);
        assert_eq!(cuerpo.as_deref(), Some(r#"{"status": "ok"}"#));
        let recibido = hilo.join().expect("hilo");
        assert!(recibido.starts_with("GET /health "), "{recibido}");
    }

    #[test]
    fn un_error_http_cuenta_como_no_levantado() {
        let (puerto, hilo) = servidor("500 Internal Server Error", "mal");
        assert_eq!(peticion(puerto, ("POST", "/descargar"), 3), None);
        assert!(hilo.join().expect("hilo").starts_with("POST /descargar "));
    }

    #[test]
    fn sin_nadie_escuchando_no_hay_respuesta() {
        let puerto = TcpListener::bind("127.0.0.1:0")
            .expect("puerto")
            .local_addr()
            .expect("dir")
            .port();
        assert_eq!(peticion(puerto, ("GET", "/health"), 3), None);
    }

    #[test]
    fn el_gestor_de_verdad_parte_de_los_puertos_de_fabrica() {
        let filas = filas_de_verdad(std::path::Path::new("/h"));
        let vistas: Vec<_> = filas
            .iter()
            .map(|f| (f.nombre.as_str(), f.puerto, f.backend, f.base.as_str()))
            .collect();
        assert_eq!(
            vistas,
            [
                ("mcode", 8790, 8791, "mcode-servidor"),
                ("omp", 8792, 8793, "modelos-servidor"),
                ("gentle-shell", 8794, 8795, "modelos-servidor"),
                ("programar", 8796, 8797, "modelos-servidor"),
                ("dsh", 8798, 8799, "modelos-servidor"),
                ("studio", 8800, 8801, "modelos-servidor"),
            ]
        );
        assert_eq!(
            filas.first().map(|f| f.carpeta.clone()),
            Some(std::path::PathBuf::from("/h/.minimax"))
        );
    }

    #[test]
    fn solo_el_gestor_sin_orden_sustituye_a_la_puerta() {
        let argv = |a: &[&str]| a.iter().map(|x| (*x).to_owned()).collect::<Vec<_>>();
        assert!(sustituye(&argv(&["mcode-servidor"])));
        assert!(sustituye(&argv(&["mcode-servidor", "--instancia", "omp"])));
        for orden in [
            "--conversion",
            "--prever",
            "--servir-imagen",
            "--motor-simulado",
            "--probar-spec",
            "--servir-modelo",
            "--estado",
            "--parar",
            "--descargar",
        ] {
            assert!(
                !sustituye(&argv(&["mcode-servidor", orden, "x"])),
                "{orden}"
            );
        }
        assert!(!sustituye(&argv(&["modelos-control"])));
        assert!(!sustituye(&[]));
    }
}
