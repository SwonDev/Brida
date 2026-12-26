//! Pruebas de integración: el flock entre procesos, el reintento del `intentar` y la
//! ejecución sin shell de `ejecutar`.

use std::fs::OpenOptions;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

use brida_nucleo::{Cerrojo, Error, ejecutar};

fn base(nombre: &str) -> std::path::PathBuf {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let ruta = std::env::temp_dir().join(format!(
        "brida-nucleo-{nombre}-{}-{nanos}",
        std::process::id()
    ));
    if let Err(causa) = std::fs::create_dir_all(&ruta) {
        panic!("al crear la carpeta de prueba {}: {causa}", ruta.display());
    }
    ruta
}

fn tomar_con_plazo(ruta: std::path::PathBuf) -> Result<Cerrojo, Error> {
    let (emisor, receptor) = mpsc::channel();
    thread::spawn(move || {
        let _ = emisor.send(Cerrojo::tomar(&ruta));
    });
    receptor
        .recv_timeout(Duration::from_secs(5))
        .map_err(|causa| {
            brida_nucleo::Error::io(
                "al esperar que termine Cerrojo::tomar en 5 s",
                std::io::Error::other(causa),
            )
        })?
}

#[test]
fn flock_externo_bloquea_intentar_y_tomar_espera_la_suelta() {
    let base = base("externo");
    let ruta = base.join("pasada.lock");
    let externo = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&ruta)
        .unwrap();
    externo.try_lock().unwrap();
    assert!(matches!(
        Cerrojo::intentar(&ruta),
        Err(Error::CerrojoOcupado { .. })
    ));
    let suelta = thread::spawn(move || {
        thread::sleep(Duration::from_millis(50));
        drop(externo);
    });
    let cerrojo = tomar_con_plazo(ruta).unwrap();
    suelta.join().unwrap();
    drop(cerrojo);
    std::fs::remove_dir_all(base).unwrap();
}

#[test]
fn intentar_reintenta_tras_un_wouldblock_breve() {
    let base = base("reintento");
    let ruta = base.join("pasada.lock");
    let externo = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&ruta)
        .unwrap();
    externo.try_lock().unwrap();
    let suelta = thread::spawn(move || {
        thread::sleep(Duration::from_millis(3));
        drop(externo);
    });
    let resultado = Cerrojo::intentar(&ruta);
    suelta.join().unwrap();
    assert!(
        resultado.is_ok(),
        "el reintento debe ganar si la suelta llega en la espera mínima"
    );
    std::fs::remove_dir_all(base).unwrap();
}

#[test]
fn intentar_espera_la_espera_minima_tras_un_wouldblock() {
    // El cerrojo externo sigue tomado durante todo el intento: el reintento espera la
    // espera mínima (10 ms, `REINTENTO_MS`) antes de devolver el mismo motivo visible.
    // Sin reintento, la llamada devuelve de inmediato y esta prueba cae.
    let base = base("espera-minima");
    let ruta = base.join("pasada.lock");
    let externo = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&ruta)
        .unwrap();
    externo.try_lock().unwrap();
    let inicio = std::time::Instant::now();
    let resultado = Cerrojo::intentar(&ruta);
    let transcurrido = inicio.elapsed();
    drop(externo);
    assert!(
        matches!(resultado, Err(Error::CerrojoOcupado { .. })),
        "el motivo visible se mantiene aunque el reintento espere"
    );
    assert!(
        transcurrido >= Duration::from_millis(10),
        "el reintento espera la espera mínima antes de devolver el motivo"
    );
    std::fs::remove_dir_all(base).unwrap();
}

#[test]
fn los_argumentos_no_pasan_por_un_shell() {
    let salida = ejecutar("/bin/echo", &["$HOME;x `id`"], 4096).unwrap();
    assert_eq!(salida.stdout, b"$HOME;x `id`\n".to_vec());
}
