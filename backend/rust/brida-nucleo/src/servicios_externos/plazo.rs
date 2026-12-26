//! `con_plazo` de `servicios_externos.py`: una función en un hilo con un plazo TOTAL, y el registro
//! de los hilos que lo agotaron (`COLGADOS`), para no lanzar otro igual mientras el anterior siga
//! colgado (un `access()` sobre un montaje de red caído no lo corta nada más que un plazo).

use std::collections::HashMap;
use std::sync::mpsc;
use std::sync::{LazyLock, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::Duration;

/// Hilos que agotaron su plazo, por clave; viven lo que el proceso, como el `COLGADOS` del módulo.
static COLGADOS: LazyLock<Mutex<HashMap<String, JoinHandle<()>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Lo que devuelve [`con_plazo`].
#[derive(Debug, PartialEq, Eq)]
pub(super) enum Plazo<T> {
    /// Terminó dentro del plazo con este valor.
    Termino(T),
    /// No terminó (o el hilo de la vez anterior con la misma clave sigue colgado).
    Colgado,
    /// El hilo murió sin devolver nada (un pánico): en el original, una excepción.
    Fallo,
}

/// Ejecuta `funcion` en un hilo y espera como mucho `plazo`.
pub(super) fn con_plazo<T, F>(clave: String, plazo: Duration, funcion: F) -> Plazo<T>
where
    T: Send + 'static,
    F: FnOnce() -> T + Send + 'static,
{
    let mut colgados = COLGADOS.lock().unwrap_or_else(PoisonError::into_inner);
    if colgados.get(&clave).is_some_and(|hilo| !hilo.is_finished()) {
        return Plazo::Colgado;
    }
    colgados.remove(&clave);
    drop(colgados);
    let (tx, rx) = mpsc::sync_channel(1);
    let Ok(hilo) = std::thread::Builder::new().spawn(move || {
        // El receptor puede haberse ido si el plazo se agotó: el valor tardío se descarta.
        let _tardio = tx.send(funcion());
    }) else {
        return Plazo::Fallo;
    };
    match rx.recv_timeout(plazo) {
        Ok(valor) => Plazo::Termino(valor),
        Err(mpsc::RecvTimeoutError::Disconnected) => Plazo::Fallo,
        Err(mpsc::RecvTimeoutError::Timeout) => {
            COLGADOS
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .insert(clave, hilo);
            Plazo::Colgado
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn un_hilo_colgado_no_se_relanza_hasta_que_acaba() {
        let clave = "prueba-colgado".to_owned();
        let lento = con_plazo(clave.clone(), Duration::from_millis(20), || {
            std::thread::sleep(Duration::from_millis(300));
            1
        });
        assert_eq!(lento, Plazo::Colgado, "agota el plazo");
        let mientras = con_plazo(clave.clone(), Duration::from_secs(1), || 2);
        assert_eq!(mientras, Plazo::Colgado, "el anterior sigue vivo");
        std::thread::sleep(Duration::from_millis(400));
        assert_eq!(
            con_plazo(clave, Duration::from_secs(1), || 3),
            Plazo::Termino(3),
            "acabado el anterior, se vuelve a lanzar"
        );
    }

    #[test]
    fn un_panico_es_un_fallo() {
        let r: Plazo<i32> = con_plazo("prueba-panico".to_owned(), Duration::from_secs(1), || {
            std::panic::panic_any("roto")
        });
        assert_eq!(r, Plazo::Fallo, "sin valor");
    }
}
