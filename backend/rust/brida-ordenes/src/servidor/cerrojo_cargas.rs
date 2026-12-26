//! El cerrojo de cargas del Mac (`_turno_de_cargar`): un modelo se enciende a la vez, sea de la instancia que sea. Quien lo
//! tiene dice qué enciende, y quien espera sabe a qué.

use std::collections::HashSet;
use std::path::Path;
use std::time::{Duration, Instant};

use brida_nucleo::convivencia::{self, Cargando};
use brida_nucleo::{Cerrojo, Error as ErrorNucleo};

use super::asegurar::{MAX_ESPERA_CARGA, error_py};
use super::dedicado::Dedicados;
use super::gestor::{Fallo, Gestor};
use super::motivo;
use super::turno::Turno;

/// El cerrojo de cargas tomado. Al soltarlo deja antes de decir qué se enciende.
pub(super) struct EnTurno {
    _cargando: Cargando,
    _cerrojo: Cerrojo,
}

/// `_turno_de_cargar(ident, turno)`: el cerrojo, o el motivo si no hay que esperarlo más o si no hace falta.
///
/// Detrás de otra carga del mismo modelo se espera a que acabe, y su rechazo vale también para quien ya lo esperaba:
/// repetir el plazo por cada petición las ponía en fila. Detrás de otro modelo que convive se espera también, porque
/// después entra seguro. Detrás de uno que no, lo que le quede a `turno`, y se dice cuál es.
pub(super) fn tomar(
    gestor: &Gestor,
    ident: &str,
    turno: &mut Turno<'_>,
) -> Result<Result<EnTurno, String>, Fallo> {
    let (rutas, llegada) = (gestor.rutas(), turno.llegada);
    let mut conviven: Option<HashSet<String>> = None;
    let fin = Instant::now() + Duration::from_secs(u64::from(MAX_ESPERA_CARGA) + 120);
    loop {
        let inicio = Instant::now();
        let cerrojo = intentar(gestor.home())?;
        if let Some(motivo) = convivencia::espera_desde(rutas, ident, llegada) {
            return Ok(Err(motivo));
        }
        if let Some(cerrojo) = cerrojo {
            let cargando = convivencia::cargando(rutas, ident, turno.queda)
                .map_err(|e| Fallo::Lanza(format!("OSError: {e}")))?;
            return Ok(Ok(EnTurno {
                _cargando: cargando,
                _cerrojo: cerrojo,
            }));
        }
        let otro = convivencia::que_se_carga(rutas);
        let entra_despues = otro.as_deref().is_some_and(|otro| {
            otro == ident
                || conviven
                    .get_or_insert_with(|| Dedicados::conviven(gestor, ident))
                    .contains(otro)
        });
        std::thread::sleep(Duration::from_millis(250));
        let agotado = if entra_despues {
            Instant::now() >= fin
        } else {
            turno.gastar(inicio);
            turno.queda.is_zero()
        };
        if agotado {
            return Ok(Err(motivo::encendiendose(rutas, ident, otro.as_deref())));
        }
    }
}

/// El cerrojo si nadie lo tiene.
fn intentar(home: &Path) -> Result<Option<Cerrojo>, Fallo> {
    let ruta = home.join(".config/modelos-locales/carga.lock");
    if let Some(carpeta) = ruta.parent() {
        std::fs::create_dir_all(carpeta)
            .map_err(|e| Fallo::Lanza(error_py(&e, &carpeta.to_string_lossy())))?;
    }
    match Cerrojo::intentar(&ruta) {
        Ok(cerrojo) => Ok(Some(cerrojo)),
        Err(ErrorNucleo::CerrojoOcupado { .. }) => Ok(None),
        Err(_) => Err(Fallo::NoPortado("un cerrojo de carga que no se abre")),
    }
}

#[cfg(test)]
mod pruebas {
    use std::sync::atomic::AtomicBool;
    use std::time::SystemTime;

    use brida_nucleo::convivencia::Falta;
    use serde_json::json;

    use super::super::banco::{Banco, hasta};
    use super::super::liberar::OCIOSO_PARA_CAMBIAR;
    use super::super::turno::PresupuestoKV;
    use super::*;

    fn banco() -> Banco {
        let propio = json!({"motor": "llamacpp"});
        Banco::nuevo(&json!({"alfa": propio, "beta": propio}), Vec::new())
    }

    /// Otro programa enciende `ident`, con el cerrojo y diciéndolo.
    fn encendiendo(banco: &Banco, ident: &str) -> EnTurno {
        EnTurno {
            _cargando: convivencia::cargando(banco.gestor.rutas(), ident, Duration::ZERO)
                .expect("cargando"),
            _cerrojo: intentar(banco.gestor.home())
                .ok()
                .flatten()
                .expect("el cerrojo libre"),
        }
    }

    /// Lo que pasa al pedir `beta` y cuánto tarda.
    fn pedir_beta(banco: &Banco) -> (Result<(), String>, Duration) {
        let kv = PresupuestoKV::default();
        let mut turno = Turno::nuevo(&kv, (1, 1), "beta");
        let inicio = Instant::now();
        let tomado = tomar(&banco.gestor, "beta", &mut turno);
        let tomado = tomado.unwrap_or_else(|_| panic!("no se pudo tomar"));
        (tomado.map(drop), inicio.elapsed())
    }

    fn rechazar(banco: &Banco) {
        let motivo = ("no hay sitio para «beta»", Falta::OtroResponde);
        convivencia::esperar(banco.gestor.rutas(), "beta", motivo, None).expect("esperar");
    }

    #[test]
    fn detras_de_otro_modelo_se_espera_lo_que_queda_y_se_dice_cual_se_enciende() {
        let banco = banco();
        let otra = encendiendo(&banco, "alfa");
        let (tomado, tardo) = pedir_beta(&banco);
        let motivo = tomado.expect_err("lo tiene otro");
        assert!(motivo.contains("«alfa» se está encendiendo"), "{motivo}");
        assert!(
            tardo >= OCIOSO_PARA_CAMBIAR && tardo < OCIOSO_PARA_CAMBIAR * 3,
            "{tardo:?}"
        );
        drop(otra);
        assert_eq!(pedir_beta(&banco).0, Ok(()));
    }

    #[test]
    fn detras_del_mismo_modelo_se_espera_a_que_acabe() {
        let banco = banco();
        let otra = encendiendo(&banco, "beta");
        std::thread::scope(|hilos| {
            hilos.spawn(move || {
                std::thread::sleep(OCIOSO_PARA_CAMBIAR * 2);
                drop(otra);
            });
            let (tomado, tardo) = pedir_beta(&banco);
            assert_eq!(tomado, Ok(()));
            assert!(tardo >= OCIOSO_PARA_CAMBIAR * 2, "{tardo:?}");
        });
    }

    /// El rechazo de quien lo estaba encendiendo vale para quien ya esperaba, y no para quien llega después.
    #[test]
    fn varias_peticiones_no_repiten_el_plazo_en_fila() {
        let banco = banco();
        let otra = encendiendo(&banco, "beta");
        std::thread::scope(|hilos| {
            let esperan: Vec<_> = (0..3).map(|_| hilos.spawn(|| pedir_beta(&banco))).collect();
            std::thread::sleep(Duration::from_millis(100));
            rechazar(&banco);
            for espera in esperan {
                let (tomado, tardo) = espera.join().expect("la petición");
                assert_eq!(tomado, Err("no hay sitio para «beta»".to_owned()));
                assert!(tardo < OCIOSO_PARA_CAMBIAR, "{tardo:?}");
            }
        });
        drop(otra);
        std::thread::sleep(Duration::from_millis(5));
        assert_eq!(pedir_beta(&banco).0, Ok(()));
    }

    /// Mientras lo tiene, los demás saben qué enciende y lo que le queda a quien lo pidió.
    #[test]
    fn quien_lo_tiene_dice_que_enciende() {
        let banco = banco();
        let rutas = banco.gestor.rutas();
        let kv = PresupuestoKV::default();
        let mut turno = Turno::nuevo(&kv, (1, 1), "beta");
        turno.queda = Duration::from_millis(500);
        let tomado = tomar(&banco.gestor, "beta", &mut turno);
        assert!(matches!(tomado, Ok(Ok(_))));
        assert_eq!(convivencia::que_se_carga(rutas).as_deref(), Some("beta"));
        let queda = convivencia::queda_para(rutas, "beta", Duration::from_secs(10));
        assert!(queda < Duration::from_secs(1), "{queda:?}");
        drop(tomado);
        assert_eq!(convivencia::que_se_carga(rutas), None);
    }

    /// OMP tiene un modelo propio y está esperando a otro: el suyo no está ocupado, y se suelta si se lo piden.
    #[test]
    fn quien_espera_no_ocupa_el_modelo_que_tenia() {
        let servicio = json!({"motor": "llamacpp", "compartido": {"puerto": 1, "servicio": "ai.prueba.gamma"}});
        let banco = Banco::nuevo(
            &json!({"alfa": {"motor": "llamacpp"}, "gamma": servicio}),
            Vec::new(),
        );
        let gestor = &banco.gestor;
        gestor.listo("alfa", ("llamacpp", ""), None);
        let otra = encendiendo(&banco, "beta");
        let puerto = banco.escuchar("omp").puerto;
        std::thread::scope(|hilos| {
            let gamma = hilos.spawn(|| {
                let cuerpo = super::super::banco::peticion_a("gamma");
                super::super::banco::pedir(puerto, "/v1/responses", &cuerpo)
            });
            hasta(|| gestor.salud()["en_vuelo"] == 1);
            assert_eq!(gestor.respuestas().de("alfa"), 0);
            assert_eq!(gestor.descargar("/descargar?si_ocioso=1").0, 200);
            let (codigo, cuerpo) = gamma.join().expect("la petición");
            assert_eq!(codigo, 503);
            assert!(cuerpo.contains("se est\\u00e1 encendiendo"), "{cuerpo}");
        });
        drop(otra);
        gestor.listo("alfa", ("llamacpp", ""), None);
        let _responde = gestor.respuestas().contar("alfa");
        let ocupado = (409, json!({"ocupado": "alfa", "instancia": "mcode"}));
        assert_eq!(gestor.descargar("/descargar?si_ocioso=1"), ocupado);
        assert_eq!(gestor.descargar("/descargar").0, 200);
    }

    /// Mientras hacía cola en su programa, a otro se le rechazó el mismo modelo: al salir, ese motivo ya no vale.
    #[test]
    fn un_rechazo_a_otro_programa_no_vale_para_quien_hacia_cola() {
        let banco = banco();
        let nunca = AtomicBool::new(false);
        let kv = PresupuestoKV::default();
        let mut primero = Turno::nuevo(&kv, (1, 1), "alfa");
        assert!(primero.esperar(&nunca));
        std::thread::scope(|hilos| {
            let beta = hilos.spawn(|| {
                let mut turno = Turno::nuevo(&kv, (1, 1), "beta");
                assert!(turno.esperar(&nunca));
                tomar(&banco.gestor, "beta", &mut turno).is_ok_and(|tomado| tomado.is_ok())
            });
            hasta(|| kv.estado()["en_cola"] == 1);
            rechazar(&banco);
            std::thread::sleep(Duration::from_millis(5));
            drop(primero);
            assert!(beta.join().expect("la petición"));
        });
    }

    #[test]
    fn un_rechazo_anterior_a_la_peticion_no_vale() {
        let banco = banco();
        rechazar(&banco);
        std::thread::sleep(Duration::from_millis(5));
        assert!(
            convivencia::espera_desde(banco.gestor.rutas(), "beta", SystemTime::UNIX_EPOCH)
                .is_some()
        );
        assert_eq!(pedir_beta(&banco).0, Ok(()));
    }
}
