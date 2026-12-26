//! El `Handler` HTTP del gestor: `/health`, `/v1/models` y `/models`, `/actividad` y `/abortar`
//! ([`super::activas`]), `/descargar`, la ruta desconocida, el proxy de `/v1/*` sin modalidad, que
//! arranca el backend ([`super::proxy`]), y el chat ([`super::chat`]); tras cada `POST`, la
//! descarga por inactividad, y `/metrics`. El gestor de verdad ([`de_verdad`]) y el del diferencial
//! ([`de_prueba`]) arrancan igual; si algo derivaría al arrancar, cede entero al original. En
//! marcha, lo que no se resuelve aquí responde 502.
use std::io::{BufRead, Write as _};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Value, json};

use super::gestor::{ESPERA_MAXIMA, Fallo, Gestor, Hermana, Instancia};
use super::http::{self, Excepcion, Peticion, Protocolo, Respuesta};
use super::principal::{self, Fila};
use super::{activas, asegurar, chat, importar, proxy};
use crate::acceso_local::{self, Rechazo};
use crate::cuerpo_http;

/// Código con el que [`de_prueba`] declina: el servidor de Rust derivaría entero al arrancar.
const DERIVA: u8 = 3;

/// Atiende una petición. Lo que el original lanzaría se anota y cierra la conexión sin responder,
/// como él. Lo que esta versión aún no reproduce (en marcha ya no hay original al que ceder) se
/// anota en el registro de la instancia y responde 502 con la pieza; si ya salió algo de la
/// respuesta (un stream con su 200, que ya acabó con un error SSE), solo cierra.
pub(super) fn atender(
    gestor: &Arc<Gestor>,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Excepcion> {
    let rechazo = acceso_local::revisar(
        &peticion.comando,
        &peticion.ruta,
        peticion.cabeceras(),
        None,
    );
    if let Some(rechazo) = rechazo {
        rechazar(gestor, rechazo, (peticion, lector), respuesta);
        return Ok(());
    }
    match atender_metodo(gestor, (peticion, lector), respuesta) {
        Ok(()) => Ok(()),
        Err(Fallo::Lanza(motivo)) => Err(Excepcion(motivo)),
        Err(Fallo::NoPortado(que)) => {
            gestor.log(&format!("NoPortado en marcha: {que}"));
            if respuesta.enviada() {
                return Err(Excepcion(no_portado(que)));
            }
            respuesta.cerrar_al_acabar();
            proxy::error(respuesta, 502, &no_portado(que));
            Ok(())
        }
    }
}

/// El cuerpo de la petición, o `None` si no se puede leer: ya se ha respondido por qué y la conexión
/// se cierra.
fn leer_cuerpo(
    gestor: &Gestor,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) -> Option<Vec<u8>> {
    let largo = acceso_local::cabecera_entera(peticion.cabeceras(), "Content-Length");
    let transferencia = acceso_local::cabecera_entera(peticion.cabeceras(), "Transfer-Encoding");
    if largo.is_some() && transferencia.is_some() {
        // Dos finales posibles: quien esté en medio puede haber entendido el otro.
        respuesta.cerrar_al_acabar();
    }
    let (largo, transferencia) = (largo.unwrap_or_default(), transferencia.unwrap_or_default());
    match cuerpo_http::leer(&largo, &transferencia, lector) {
        Ok(cuerpo) => Some(cuerpo),
        Err(rechazo) => {
            rechazar(gestor, rechazo, (peticion, lector), respuesta);
            None
        }
    }
}

/// Responde por qué no se atiende la petición y cierra la conexión, que tiene el cuerpo sin leer o a
/// medias.
fn rechazar(
    gestor: &Gestor,
    rechazo: Rechazo,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) {
    acceso_local::descartar_cuerpo(respuesta.cliente(), peticion.cabeceras(), lector);
    respuesta.cerrar_al_acabar();
    let motivo = rechazo.mensaje(gestor.rutas().entorno());
    let cuerpo = volcar(&json!({"error": {"message": motivo}}));
    let cabeceras = [
        ("Content-Type", "application/json".to_owned()),
        ("Content-Length", cuerpo.len().to_string()),
        ("Connection", "close".to_owned()),
    ];
    let cabeceras = cabeceras.map(|(nombre, valor)| (nombre.into(), valor.into_bytes()));
    if respuesta.comenzar(rechazo.codigo, &cabeceras).is_ok() {
        let _ = respuesta.escribir(cuerpo.as_bytes());
    }
}

/// `do_GET` o `do_POST`.
fn atender_metodo(
    gestor: &Arc<Gestor>,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    if peticion.comando == "POST" {
        return atender_post(gestor, (peticion, lector), respuesta);
    }
    // No se usa, pero sin leer se tomaría por la petición siguiente.
    if leer_cuerpo(gestor, (peticion, lector), respuesta).is_none() {
        return Ok(());
    }
    let ruta = peticion.ruta.split('?').next().unwrap_or_default();
    let datos = match ruta.trim_end_matches('/') {
        "/health" => gestor.salud(),
        "/actividad" => gestor.activas().actividad(gestor.instancia()),
        "/metrics" => return metricas(gestor, respuesta),
        "/v1/models" | "/models" => gestor.modelos()?,
        r if r.starts_with("/v1/") => {
            return proxy::proxy(gestor, (peticion, Vec::new()), respuesta);
        }
        _ => {
            desconocida(peticion, respuesta);
            return Ok(());
        }
    };
    respuesta.json(200, volcar(&datos).as_bytes());
    Ok(())
}

/// `do_POST`: al acabar, responda o no, programa la descarga de los clientes sin sesión.
fn atender_post(
    gestor: &Arc<Gestor>,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let resultado = atender_ruta_post(gestor, (peticion, lector), respuesta);
    gestor.programar_sin_envoltorio();
    resultado
}

/// Las rutas de `do_POST`. Todas leen el cuerpo, lo usen o no: en una conexión persistente, lo que
/// quedara se tomaría por la petición siguiente.
fn atender_ruta_post(
    gestor: &Arc<Gestor>,
    (peticion, lector): (&Peticion, &mut dyn BufRead),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let ruta = peticion.ruta.split('?').next().unwrap_or_default();
    let ruta = ruta.trim_end_matches('/');
    if matches!(ruta, "/abortar" | "/descargar") {
        let Some(cuerpo) = leer_cuerpo(gestor, (peticion, lector), respuesta) else {
            return Ok(());
        };
        if ruta == "/abortar" {
            return abortar(gestor, &cuerpo, respuesta);
        }
        let (codigo, cuerpo) = gestor.descargar(&peticion.ruta);
        respuesta.json(codigo, volcar(&cuerpo).as_bytes());
        return Ok(());
    }
    // La petición ya cuenta mientras llega su cuerpo: nadie apaga el modelo entretanto.
    let _en_vuelo = gestor.en_vuelo();
    let Some(cuerpo) = leer_cuerpo(gestor, (peticion, lector), respuesta) else {
        return Ok(());
    };
    if ruta.ends_with("/chat/completions") {
        return chat::chat(gestor, (peticion, cuerpo), respuesta);
    }
    if peticion.ruta.starts_with("/v1/") {
        return proxy::proxy(gestor, (peticion, cuerpo), respuesta);
    }
    desconocida(peticion, respuesta);
    Ok(())
}

/// `POST /abortar {"id": …}`: marca la petición para que el bombeo la corte tras su siguiente
/// trozo. Solo se miran los primeros 1024 bytes del cuerpo.
fn abortar(gestor: &Gestor, cuerpo: &[u8], respuesta: &mut Respuesta<'_>) -> Result<(), Fallo> {
    let cuerpo = &cuerpo[..cuerpo.len().min(1024)];
    let datos = if cuerpo.is_empty() {
        Some(json!({}))
    } else {
        proxy::json_de(cuerpo)?
    };
    let id = activas::id_de(datos.as_ref())
        .map_err(|()| Fallo::Lanza("AttributeError: el cuerpo no es un objeto".into()))?;
    let id = id.filter(|id| gestor.activas().abortar(id));
    let (codigo, cuerpo) = match id {
        Some(id) => (200, json!({"abortada": id})),
        None => (
            404,
            json!({"error": {"message": "no hay ninguna petición con ese id"}}),
        ),
    };
    respuesta.json(codigo, volcar(&cuerpo).as_bytes());
    Ok(())
}

/// El 404 de una ruta que no existe, con la ruta entera (consulta incluida).
/// `GET /metrics`: el archivo de métricas Prometheus que escribe el vigilante, solo si el usuario
/// activó el ajuste `prometheus_http` (si no, 404). Si el archivo no se puede leer, va vacío.
fn metricas(gestor: &Gestor, respuesta: &mut Respuesta<'_>) -> Result<(), Fallo> {
    let rutas = gestor.rutas();
    // `json.load` acepta `NaN` e `Infinity`, que `serde_json` rechaza: ese `gestor.json` lo lee el original.
    if let Ok(texto) = std::fs::read_to_string(rutas.ajustes()) {
        let fiel = match serde_json::from_str::<Value>(&texto) {
            Ok(valor) => json_py::fiel(&valor),
            Err(_) => !texto.contains("NaN") && !texto.contains("Infinity"),
        };
        if !fiel {
            return Err(Fallo::NoPortado("un gestor.json que solo lee Python"));
        }
    }
    let ajuste = rutas.ajuste("prometheus_http");
    if ajuste.no_es_objeto {
        // El `warning` de `logging` sin configurar sale por la salida de errores, sin más.
        let _ = writeln!(
            std::io::stderr(),
            "gestor.json no es un objeto: ignoro sus ajustes"
        );
    }
    if !json_py::verdadero(ajuste.valor.as_ref()) {
        proxy::error(respuesta, 404, "métricas Prometheus desactivadas");
        return Ok(());
    }
    let cuerpo = std::fs::read(rutas.estado("metricas.prom")).unwrap_or_default();
    respuesta.enviar(200, b"text/plain; version=0.0.4; charset=utf-8", &cuerpo);
    Ok(())
}

fn desconocida(peticion: &Peticion, respuesta: &mut Respuesta<'_>) {
    let mensaje = format!("ruta desconocida: {}", peticion.ruta);
    let cuerpo = json!({"error": {"message": mensaje}});
    respuesta.json(404, volcar(&cuerpo).as_bytes());
}

/// El texto de lo que esta versión aún no reproduce, el mismo que el error SSE de un
/// stream.
fn no_portado(que: &str) -> String {
    format!("aún no está portado: {que}")
}

/// `json.dumps(datos)`: separadores de Python y todo en ASCII.
fn volcar(datos: &Value) -> String {
    json_py::a_ascii(&json_py::volcar(datos))
}

/// El gestor de una instancia en un puerto del bloque de pruebas, solo con `GESTOR_PRUEBA`: el
/// `main` del gestor ([`principal::arrancar`]) con el socket de sesión en `socket` y el puerto del
/// gestor, el de su backend y los de las demás instancias de `todas` en el bloque, no en los fijos,
/// que en este Mac usan los gestores de verdad. Sale con 2 si no es una prueba o algún puerto cae
/// fuera del bloque, con 3 si el servidor de Rust derivaría al arrancar (ajustes o catálogo que el
/// original lee con avisos o de otra forma) y si no, con el código de `arrancar`.
pub(super) fn de_prueba(
    rutas: &RutasBrida,
    instancia: &str,
    (puerto, backend, socket): (&str, &str, &Path),
    todas: &[(&str, PathBuf, &str)],
) -> u8 {
    let en_rango = |texto: &str| {
        super::simulado::rango_prueba().and_then(|(desde, hasta)| {
            texto
                .parse::<u16>()
                .ok()
                .filter(|p| (desde..hasta).contains(&i64::from(*p)))
        })
    };
    let prueba = std::env::var_os("GESTOR_PRUEBA").is_some_and(|v| !v.is_empty());
    let (Some(puerto), Some(backend), true) = (en_rango(puerto), en_rango(backend), prueba) else {
        return 2;
    };
    // Como `gestor_original.py`: los puertos fijos de las demás instancias los usan los gestores de
    // verdad de este Mac, así que pasan a los siguientes del bloque, con el de su gestor igual al de
    // su backend. Todos tienen que caer en el bloque de pruebas.
    let mut filas = Vec::with_capacity(todas.len());
    let mut siguiente = 1_u16;
    for (nombre, carpeta, base) in todas {
        let (propio_gestor, propio_backend) = if *nombre == instancia {
            (puerto, backend)
        } else {
            let Some(propio) = backend
                .checked_add(siguiente)
                .and_then(|p| en_rango(&p.to_string()))
            else {
                return 2;
            };
            siguiente += 1;
            (propio, propio)
        };
        filas.push(Fila {
            nombre: (*nombre).to_owned(),
            puerto: propio_gestor,
            backend: propio_backend,
            carpeta: carpeta.clone(),
            base: (*base).to_owned(),
        });
    }
    de_verdad(rutas, instancia, &filas, socket).unwrap_or(DERIVA)
}

/// Si el gestor sabe arrancar todos los modelos del catálogo. Con uno que no, cede entero al original
/// antes de levantarse: en marcha, ese modelo respondería siempre el 502 de lo que no se resuelve
/// aquí.
pub(super) fn sabe_cargar_el_catalogo(rutas: &RutasBrida, home: &Path) -> bool {
    match importar::leer_catalogo(rutas, home) {
        importar::Lectura::Leido { catalogo, .. } => catalogo.values().all(asegurar::sabe_cargar),
        importar::Lectura::NoPortado(_) | importar::Lectura::Lanza(_) => false,
    }
}

/// El gestor de una instancia con sus `filas`: el de verdad (el que lanza launchd, con los puertos
/// fijos) o el de [`de_prueba`], con el socket de sesión en `socket`. `None` si el servidor de Rust
/// derivaría al arrancar, siempre antes de cualquier efecto (también si [`principal::arrancar`]
/// cede); si no, el código de salida de `arrancar`.
pub(super) fn de_verdad(
    rutas: &RutasBrida,
    instancia: &str,
    filas: &[Fila],
    socket: &Path,
) -> Option<u8> {
    let propia = filas.iter().find(|f| f.nombre == instancia)?;
    let hermanas = filas
        .iter()
        .filter(|f| f.nombre != instancia)
        .map(|f| Hermana {
            nombre: f.nombre.clone(),
            puerto: f.puerto,
            backend: f.backend,
        })
        .collect();
    let (carpeta, base) = (propia.carpeta.as_path(), propia.base.as_str());
    crate::claves_motor::instalar(rutas);
    let home = crate::casa::home()?;
    let gracia = importar::ajustes_validos(rutas, instancia)
        .and_then(|()| importar::gracia(rutas, instancia));
    // Una gracia que el `Timer` del original no puede esperar, o un `retencion.json` que leería
    // distinto, cambian lo que haría al programar la descarga.
    let gracia = gracia.filter(|g| g.segundos <= ESPERA_MAXIMA)?;
    crate::modelos_control::retencion::leer(rutas)?;
    // `LOG_BACKEND`: el de mcode vive con el de MiniMax; los demás, junto al registro.
    let registro_backend = if instancia == "mcode" {
        home.join(".minimax/mcode-backend.log")
    } else {
        carpeta.join(format!("{base}-backend.log"))
    };
    let ajustes = super::ajustes::efectivos(rutas, instancia)?;
    let datos = Instancia {
        nombre: instancia,
        registro: carpeta.join(format!("{base}.log")),
        registro_backend,
        puerto_backend: propia.backend,
        ajustes,
        hermanas,
    };
    let gestor = Arc::new(Gestor::nuevo(rutas, &home, datos, gracia)?);
    let arranque = principal::Arranque {
        propia,
        todas: filas,
        socket,
    };
    let atiende = Arc::clone(&gestor);
    let codigo = principal::arrancar(&gestor, &arranque, move |flujo| {
        http::conexion(flujo, Protocolo::Http11, &["GET", "POST"], &|p, l, r| {
            atender(&atiende, (p, l), r)
        });
    });
    (codigo != principal::CEDE).then_some(codigo)
}

#[cfg(test)]
mod pruebas {
    use std::io::{ErrorKind, Read as _, Write as _};
    use std::net::TcpStream;
    use std::time::Duration;

    use serde_json::json;

    use crate::servidor::banco::Banco;

    /// Las líneas de estado de las respuestas a `peticiones` por una sola conexión, y todo lo leído.
    fn estados(puerto: u16, peticiones: &str) -> (Vec<String>, String) {
        let mut cliente = TcpStream::connect(("127.0.0.1", puerto)).unwrap();
        cliente.write_all(peticiones.as_bytes()).unwrap();
        // Sin cerrar la escritura: es el gestor quien tiene que cerrar la conexión.
        cliente
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let mut leido = String::new();
        if let Err(error) = cliente.read_to_string(&mut leido) {
            // El gestor cerró con datos sin leer.
            assert_eq!(error.kind(), ErrorKind::ConnectionReset, "{error}");
        }
        let estados = leido
            .split("HTTP/1.1 ")
            .skip(1)
            .map(|r| r.split(' ').next().unwrap_or_default().to_owned())
            .collect();
        (estados, leido)
    }

    fn peticion(inicio: &str, cabecera: &str, cuerpo: &str) -> String {
        format!(
            "{inicio} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n{cabecera}\r\n\r\n{cuerpo}"
        )
    }

    /// Las rutas con el estado de una petición que se lee bien; ninguna necesita un motor.
    const RUTAS: [(&str, &str); 6] = [
        ("POST /v1/chat/completions", "400"),
        ("POST /v1/completions", "400"),
        ("POST /abortar", "404"),
        ("POST /descargar", "200"),
        ("POST /nada", "404"),
        ("GET /health", "200"),
    ];

    #[test]
    fn la_conexion_sigue_en_su_sitio_tras_cualquier_cuerpo() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let puerto = banco.escuchar("mcode").puerto;
        let salud = peticion("GET /health", "Connection: close", "");
        for (inicio, estado) in RUTAS {
            for (cabecera, cuerpo) in [
                (
                    "Transfer-Encoding: chunked",
                    "1\r\n[\r\n1;x\r\n{\r\n0\r\nX: y\r\n\r\n",
                ),
                ("Content-Length: 2", "[{"),
            ] {
                // `/abortar` sí mira el suyo: el JSON roto cuenta como si no hubiera id.
                let peticiones = format!("{}{salud}", peticion(inicio, cabecera, cuerpo));
                let (vistos, leido) = estados(puerto, &peticiones);
                assert_eq!(vistos, [estado, "200"], "{inicio} {cabecera}: {leido}");
            }
        }
    }

    #[test]
    fn dos_finales_posibles_no_dejan_nada_en_la_conexion() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let puerto = banco.escuchar("mcode").puerto;
        let salud = peticion("GET /health", "Connection: close", "");
        let trozos = "2\r\n{}\r\n0\r\n\r\n";
        // Más de lo que se descarta de un cuerpo rechazado.
        let largo = "x".repeat(1 << 20);
        let casos: [(&str, &str, &[&str]); 7] = [
            (
                "Transfer-Encoding:\r\nTransfer-Encoding: chunked",
                trozos,
                &["501"],
            ),
            (
                "Transfer-Encoding: chunked\r\nTransfer-Encoding: gzip",
                trozos,
                &["501"],
            ),
            ("Content-Length: 0\r\nContent-Length: 2", "{}", &["400"]),
            // Se atiende por los trozos y se cierra, como pide RFC 9112 (6.1).
            (
                "Content-Length: 12\r\nTransfer-Encoding: chunked",
                trozos,
                &["404"],
            ),
            ("Transfer-Encoding: gzip", &largo, &["501"]),
            // Una cabecera partida en dos líneas es una sola.
            ("Content-Length:\r\n 2", "{}", &["404", "200"]),
            ("Transfer-Encoding:\r\n chunked", trozos, &["404", "200"]),
        ];
        for (cabeceras, cuerpo, esperados) in casos {
            let peticiones = format!("{}{salud}", peticion("POST /nada", cabeceras, cuerpo));
            assert_eq!(estados(puerto, &peticiones).0, esperados, "{cabeceras}");
        }
    }

    #[test]
    fn un_cuerpo_que_no_se_puede_leer_se_contesta_y_cierra() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let puerto = banco.escuchar("mcode").puerto;
        let salud = peticion("GET /health", "Connection: close", "");
        for (inicio, _) in RUTAS {
            for (cabecera, cuerpo, estado, motivo) in [
                ("Transfer-Encoding: gzip", "x", "501", "Brida solo admite"),
                ("Transfer-Encoding: chunked", "z\r\n", "400", "incompleto"),
                (
                    "Transfer-Encoding: chunked",
                    "fffffffff\r\n",
                    "413",
                    "supera",
                ),
                ("Content-Length: -1", "", "400", "Content-Length no es"),
            ] {
                let peticiones = format!("{}{salud}", peticion(inicio, cabecera, cuerpo));
                let (vistos, leido) = estados(puerto, &peticiones);
                assert_eq!(vistos, [estado], "{inicio} {cabecera}: {leido}");
                assert!(leido.contains("Connection: close\r\n"), "{leido}");
                assert!(leido.contains(motivo), "{leido}");
            }
        }
    }
}
