//! `_servir_chat` con `stream`: el 200 sale enseguida, para que el cliente no espere en seco, y
//! mientras se espera el turno y se asegura el backend se manda un comentario SSE cada 5 s, que
//! los clientes ignoran. Un fallo antes de la respuesta del backend solo puede ir ya por el stream.
//!
//! Lo que esta versión no reproduce y solo se descubre con el 200 ya enviado (el estado cambió
//! mientras se esperaba el turno) no puede dejar al cliente colgado: el stream acaba con un error
//! SSE, su `[DONE]` y el cierre de los trozos, y la conexión se cierra.

use std::io;
use std::net::TcpStream;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::relay::{self, Cabecera, Relay};
use super::{Chat, anotar_espera, otro_ocupado, reapuntar_modelo, vigia};
use crate::servidor::activas::EnEspera;
use crate::servidor::asegurar::{self, Asegurado, Otros};
use crate::servidor::dedicado::Dedicado;
use crate::servidor::gestor::{Fallo, Gestor};
use crate::servidor::http::{Peticion, Respuesta};
use crate::servidor::motivo;
use crate::servidor::turno::{Turno, tokens_estimados};

/// Cada cuánto se manda un latido mientras se espera.
const LATIDO: Duration = Duration::from_secs(5);

/// Cómo acabó la espera.
enum Espera {
    /// El hilo que espera y asegura respondió.
    Lista(Asegurado),
    /// Un latido no se pudo escribir: el cliente se fue.
    Cortada,
}

/// `_servir_chat(..., streaming=True, ...)`.
pub(super) fn servir(
    gestor: &Arc<Gestor>,
    chat: Chat,
    peticion: &Peticion,
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let kv = chat.presupuesto(gestor);
    let compatibles = chat.modelos_compatibles(gestor);
    let Chat {
        ident,
        crudo,
        mut datos,
        mlx,
        capacidad,
        dedicado,
        recuperable,
        sesion,
        ..
    } = chat;
    // Un servidor dedicado no carga nada en la instancia: no hay nada que prever.
    let destino = match &dedicado {
        Some(dedicado) => Destino::Dedicado(dedicado),
        None => Destino::Propio(asegurar::prever(gestor, &ident)?),
    };
    let estimados = tokens_estimados(&crudo);
    let kv = kv.as_deref().unwrap_or_else(|| gestor.kv());
    let turno = Turno::con_conviven(kv, (capacidad, estimados), &ident, compatibles);
    let mut turno = Dedicado::sin_esperar_a_que_carguen(dedicado.as_ref(), (gestor, &ident), turno);
    let cabeceras: Vec<(Vec<u8>, Vec<u8>)> = [
        ("Content-Type", "text/event-stream"),
        ("Cache-Control", "no-cache"),
        ("Transfer-Encoding", "chunked"),
    ]
    .iter()
    .map(|(nombre, valor)| (nombre.as_bytes().to_vec(), valor.as_bytes().to_vec()))
    .collect();
    if respuesta.comenzar(200, &cabeceras).is_err() {
        return Ok(());
    }
    let cliente = respuesta.cliente();
    let latir = |datos: &[u8]| relay::escribir_trozo(respuesta, datos);
    let en_espera = gestor.activas().esperar(&ident, sesion.as_deref());
    let espera = esperar(LATIDO, &ident, &latir, |abandonado, admitido| {
        arrancar(
            gestor,
            (&ident, destino),
            &mut turno,
            cliente,
            (abandonado, admitido, &en_espera),
        )
    });
    drop(en_espera);
    match espera {
        Espera::Cortada => return Ok(()),
        Espera::Lista(Err(fallo)) => return Err(cerrar_derivado(respuesta, fallo)),
        Espera::Lista(Ok(Err(motivo))) => {
            let mensaje = motivo::para_la_persona(gestor, &ident, &motivo);
            relay::error_sse(respuesta, &mensaje);
            let _ = respuesta.escribir(b"0\r\n\r\n");
            return Ok(());
        }
        Espera::Lista(Ok(Ok(()))) => {}
    }
    let crudo = if mlx {
        reapuntar_modelo(&mut datos).unwrap_or(crudo)
    } else {
        crudo
    };
    let relay = Relay {
        gestor,
        ident: &ident,
        crudo: &crudo,
        peticion,
        sesion: sesion.as_deref(),
        stream: true,
        turno: Mutex::new(turno),
        dedicado: dedicado.as_ref(),
        recuperable: dedicado.as_ref().or(recuperable.as_ref()),
    };
    relay
        .relay(respuesta, (Cabecera::Enviada, true))
        .map_err(|fallo| cerrar_derivado(respuesta, fallo))
}

/// Lo que no se resuelve aquí (o lo que lanza) con el 200 ya enviado: un error SSE con su
/// `[DONE]` y el cierre de los trozos, para que el cliente no se quede esperando. El fallo sigue
/// su camino, y la conexión se cierra al anotarlo.
fn cerrar_derivado(respuesta: &Respuesta<'_>, fallo: Fallo) -> Fallo {
    let mensaje = match &fallo {
        Fallo::NoPortado(que) => format!("aún no está portado: {que}"),
        Fallo::Lanza(motivo) => format!("error del gestor: {motivo}"),
    };
    relay::error_sse(respuesta, &mensaje);
    let _ = respuesta.escribir(b"0\r\n\r\n");
    fallo
}

/// El hilo `arrancar` (`trabajo`) y los latidos de cada `intervalo`: «esperando sitio» mientras no
/// hay turno y «cargando» después. `trabajo` recibe `abandonado`, que se marca si un latido no se
/// puede escribir, y `admitido`, que marca él al conseguir el turno.
fn esperar<T>(
    intervalo: Duration,
    ident: &str,
    latir: &(dyn Fn(&[u8]) -> io::Result<()> + Sync),
    trabajo: T,
) -> Espera
where
    T: FnOnce(&AtomicBool, &AtomicBool) -> Asegurado + Send,
{
    let abandonado = AtomicBool::new(false);
    let admitido = AtomicBool::new(false);
    std::thread::scope(|hilos| {
        let (listo, espera) = mpsc::channel();
        let (abandonado, admitido_ref) = (&abandonado, &admitido);
        hilos.spawn(move || {
            let _ = listo.send(trabajo(abandonado, admitido_ref));
        });
        loop {
            match espera.recv_timeout(intervalo) {
                Ok(resultado) => return Espera::Lista(resultado),
                Err(RecvTimeoutError::Timeout) => {
                    let aviso = if admitido.load(Ordering::SeqCst) {
                        format!(": cargando {ident}\n\n")
                    } else {
                        ": esperando sitio en la caché KV (otra petición la ocupa)\n\n".to_owned()
                    };
                    if latir(aviso.as_bytes()).is_err() {
                        // Deja la cola; el turno se suelta al acabar.
                        abandonado.store(true, Ordering::SeqCst);
                        return Espera::Cortada;
                    }
                }
                Err(RecvTimeoutError::Disconnected) => {
                    return Espera::Lista(Err(Fallo::Lanza("el motor no respondió".into())));
                }
            }
        }
    })
}

/// Lo que hay que asegurar tras el turno.
enum Destino<'d> {
    /// El backend de la instancia, con lo que se previó de los otros modelos.
    Propio(Otros),
    /// Un servidor dedicado.
    Dedicado(&'d Dedicado),
}

/// `arrancar()`: el turno, con su vigía, y después `asegurar_backend`.
fn arrancar(
    gestor: &Gestor,
    (ident, destino): (&str, Destino<'_>),
    turno: &mut Turno<'_>,
    cliente: &TcpStream,
    (abandonado, admitido, espera): (&AtomicBool, &AtomicBool, &EnEspera<'_>),
) -> Asegurado {
    if !vigia::esperar_turno(turno, cliente, abandonado) {
        return Ok(Err(otro_ocupado(gestor, ident, turno)
            .unwrap_or_else(|| "el cliente se fue mientras esperaba".into())));
    }
    admitido.store(true, Ordering::SeqCst);
    espera.admitida();
    anotar_espera(gestor, ident, turno);
    match destino {
        Destino::Propio(otros) => {
            let como = (otros, asegurar::Modo::Normal);
            asegurar::asegurar_tras(gestor, ident, como, turno)
        }
        Destino::Dedicado(dedicado) => dedicado.asegurar(gestor, ident, turno),
    }
}

#[cfg(test)]
mod pruebas {
    use std::sync::Mutex;

    use super::super::SIN_LIMITE;
    use super::*;
    use crate::servidor::turno::PresupuestoKV;

    /// Dos peticiones a modelos distintos: la segunda espera a que la primera suelte su turno y,
    /// mientras, el latido dice que espera sitio; ya admitida, que carga.
    #[test]
    fn el_latido_dice_esperando_sitio_y_despues_cargando() {
        let kv = PresupuestoKV::default();
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(&kv, (SIN_LIMITE, 10), "a");
        assert!(primero.esperar(&nunca));
        let avisos = Mutex::new(Vec::new());
        let latir = |datos: &[u8]| {
            avisos
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .push(String::from_utf8_lossy(datos).into_owned());
            Ok(())
        };
        let corto = Duration::from_millis(20);
        let espera = std::thread::scope(|hilos| {
            hilos.spawn(move || {
                std::thread::sleep(corto * 6);
                drop(primero);
            });
            esperar(corto, "b", &latir, |abandonado, admitido| {
                let mut segundo = Turno::nuevo(&kv, (SIN_LIMITE, 10), "b");
                assert!(segundo.esperar(abandonado));
                admitido.store(true, Ordering::SeqCst);
                std::thread::sleep(corto * 4);
                Ok(Ok(()))
            })
        });
        assert!(matches!(espera, Espera::Lista(Ok(Ok(())))));
        let avisos = avisos
            .into_inner()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let sitio = ": esperando sitio en la caché KV (otra petición la ocupa)\n\n";
        let primero_cargando = avisos.iter().position(|a| a == ": cargando b\n\n");
        assert_eq!(avisos.first().map(String::as_str), Some(sitio));
        assert!(primero_cargando.is_some_and(|i| avisos[..i].iter().all(|a| a == sitio)));
    }

    /// Un latido que no se puede escribir marca el abandono, que saca a la petición de la cola.
    #[test]
    fn un_latido_fallido_abandona_la_cola() {
        let kv = PresupuestoKV::default();
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(&kv, (SIN_LIMITE, 10), "a");
        assert!(primero.esperar(&nunca));
        let latir = |_: &[u8]| Err(io::Error::from(io::ErrorKind::BrokenPipe));
        let espera = esperar(Duration::from_millis(20), "b", &latir, |abandonado, _| {
            let mut segundo = Turno::nuevo(&kv, (SIN_LIMITE, 10), "b");
            assert!(!segundo.esperar(abandonado));
            Ok(Ok(()))
        });
        assert!(matches!(espera, Espera::Cortada));
        assert_eq!(kv.estado()["en_cola"], 0);
    }
}
