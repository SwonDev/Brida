//! El `Gestor` de `mcode-servidor`: el estado que comparten las peticiones del servidor de una
//! instancia, tras un `Mutex` como el `gestor.lock` del original: el catálogo con su relectura por
//! `mtime`, lo que enseña `/health` y el backend que arrancó (`backend_pid`, `backend_modelo`), con
//! su parada. Cómo se asegura un modelo vive en [`super::asegurar`]; las sesiones y la descarga por
//! inactividad, en [`inactividad`].

use std::collections::HashMap;
use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, TryLockError};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::{RutasBrida, json_py, panel, puertos_gestores};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::activas::Activas;
use super::dedicado::{Dedicado, Dedicados};
use super::huella::Espaciado;
use super::importar::{self, Gracia, Lectura};
use super::liberar::Registro;
use super::turno::{PresupuestoKV, Respuestas};
use crate::http_local::{self, Contacto};

mod inactividad;

pub(super) use inactividad::{ESPERA_MAXIMA, servir_sesiones};

/// Por qué una petición no se responde.
pub(super) enum Fallo {
    /// El original lanza: anota la traza y cierra sin responder.
    Lanza(String),
    /// Una rama que esta versión aún no reproduce.
    NoPortado(&'static str),
}

/// `/health` filtrado del servidor MTPLX. Solo se consulta el loopback y se lee un máximo de 64 KiB.
fn salud_mtplx(puerto: u16) -> Value {
    if puerto == 0 {
        return salud_mtplx_desconocida("El puerto del servicio MTPLX no es válido.");
    }
    let agente: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_millis(1500)))
        .http_status_as_error(false)
        .max_redirects(0)
        .max_redirects_will_error(false)
        .proxy(None)
        .build()
        .into();
    let url = format!("http://127.0.0.1:{puerto}/health");
    let mut peticion = agente.get(&url).header("Connection", "close");
    if let Some(clave) = crate::claves_motor::leer(puerto) {
        peticion = peticion.header("Authorization", format!("Bearer {clave}"));
    }
    let respuesta = match peticion.call() {
        Ok(respuesta) => respuesta,
        Err(error) => {
            let clase = match error {
                ureq::Error::Timeout(_) => "TimeoutError",
                ureq::Error::Io(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => {
                    "ConnectionRefusedError"
                }
                ureq::Error::Io(error)
                    if matches!(
                        error.kind(),
                        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
                    ) =>
                {
                    "TimeoutError"
                }
                ureq::Error::Io(_) => "OSError",
                _ => "HTTPException",
            };
            return salud_mtplx_desconocida(&format!(
                "No se pudo consultar el estado de MTPLX ({clase})."
            ));
        }
    };
    let codigo = respuesta.status().as_u16();
    if codigo != 200 {
        return salud_mtplx_desconocida(&format!(
            "MTPLX respondió con un error al consultar su estado (HTTP {codigo})."
        ));
    }
    let mut cuerpo = Vec::new();
    if respuesta
        .into_body()
        .into_reader()
        .take(65_537)
        .read_to_end(&mut cuerpo)
        .is_err()
    {
        return salud_mtplx_desconocida("No se pudo consultar el estado de MTPLX (HTTPException).");
    }
    if cuerpo.len() > 65_536 {
        return salud_mtplx_desconocida(
            "La respuesta de MTPLX sobre su estado supera el límite permitido.",
        );
    }
    let Ok(datos) = serde_json::from_slice::<Value>(&constantes_json_py(&cuerpo)) else {
        return salud_mtplx_desconocida(
            "La respuesta de MTPLX sobre su estado no es JSON UTF-8 válido.",
        );
    };
    normalizar_salud_mtplx(&datos).unwrap_or_else(|| {
        salud_mtplx_desconocida(
            "La respuesta de MTPLX sobre su estado no es un objeto JSON válido.",
        )
    })
}

/// Sustituye, fuera de las cadenas, los constantes que acepta `json.loads` (`NaN`, `Infinity`,
/// `-Infinity`) por `[null]`: un valor JSON que no es nulo, booleano, número ni texto y que es
/// verdadero, igual que esos flotantes en Python. Así un `/health` con `NaN` se normaliza como el
/// original en vez de rechazarse como JSON roto.
fn constantes_json_py(cuerpo: &[u8]) -> Vec<u8> {
    let mut salida = Vec::with_capacity(cuerpo.len());
    let (mut en_cadena, mut escapado, mut i) = (false, false, 0usize);
    while i < cuerpo.len() {
        let byte = cuerpo[i];
        if en_cadena {
            salida.push(byte);
            if escapado {
                escapado = false;
            } else if byte == b'\\' {
                escapado = true;
            } else if byte == b'"' {
                en_cadena = false;
            }
            i += 1;
            continue;
        }
        if byte == b'"' {
            en_cadena = true;
            salida.push(byte);
            i += 1;
        } else if cuerpo[i..].starts_with(b"-Infinity") {
            salida.extend_from_slice(b"[null]");
            i += 9;
        } else if cuerpo[i..].starts_with(b"NaN") {
            salida.extend_from_slice(b"[null]");
            i += 3;
        } else if cuerpo[i..].starts_with(b"Infinity") {
            salida.extend_from_slice(b"[null]");
            i += 8;
        } else {
            salida.push(byte);
            i += 1;
        }
    }
    salida
}

fn salud_mtplx_desconocida(motivo: &str) -> Value {
    json!({
        "estado": "desconocido",
        "motivo": motivo,
        "motor_nativo": null,
        "version_motor_nativo": null,
        "cobertura_rondas_pct": null,
        "modo_generacion": null,
        "drafter_activo": null,
        "motivo_drafter_no_disponible": null,
        "motivo_vuelta_atras": null,
    })
}

/// Adapta el contrato público de MTPLX 3 sin incluir campos internos o texto de generaciones.
fn normalizar_salud_mtplx(datos: &Value) -> Option<Value> {
    let datos = datos.as_object()?;
    let runtime = datos.get("smode_runtime").and_then(Value::as_object);
    let activo = datos.get("native_engine_active").and_then(Value::as_bool);
    let version = datos
        .get("native_engine_version")
        .and_then(Value::as_str)
        .filter(|s| version_mtplx_valida(s));
    let rondas = datos
        .get("native_round_pct")
        .and_then(Value::as_f64)
        .filter(|n| n.is_finite() && (0.0..=100.0).contains(n))
        .map(|n| json_py::redondear(n, 2));
    let motivo_drafter_original = runtime.and_then(|m| m.get("block_drafter_unavailable_reason"));
    let drafter = runtime
        .and_then(|m| m.get("block_drafter_active"))
        .and_then(Value::as_bool)
        .or_else(|| {
            motivo_drafter_original
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty())
                .then_some(false)
        });
    let modo_original = datos.get("generation_mode").and_then(Value::as_str);
    let modo = modo_original.filter(|s| modo_mtplx_valido(s)).map(|s| {
        if s.eq_ignore_ascii_case("mtp") {
            "MTP"
        } else {
            s
        }
    });
    let decline_original = datos.get("top_decline_reason");
    let decline = motivo_vuelta_atras_mtplx(decline_original);
    let motivo_drafter = motivo_drafter_mtplx(motivo_drafter_original);
    let razon_decline_valida = decline_original.is_some_and(|v| v.is_null() || v.is_string());
    let razon_drafter_valida = motivo_drafter_original.is_none_or(|v| v.is_null() || v.is_string());
    let runtime_valido = runtime.is_some();
    let drafter_completo = runtime.is_some_and(|m| {
        m.get("block_drafter_active").is_some_and(Value::is_boolean)
            || motivo_drafter_original.is_some_and(|v| json_py::verdadero(Some(v)))
    });
    let completo = activo.is_some()
        && version.is_some()
        && rondas.is_some()
        && decline_original.is_some()
        && razon_decline_valida
        && runtime_valido
        && modo.is_some()
        && drafter_completo
        && razon_drafter_valida;
    let (estado, motivo) = if !completo {
        (
            "desconocido",
            Some("A la respuesta de MTPLX sobre su estado le faltan datos que da la versión 3."),
        )
    } else if decline.is_some()
        || motivo_drafter.is_some()
        || activo == Some(false)
        || drafter == Some(false)
    {
        (
            "degradado",
            decline
                .as_deref()
                .or(motivo_drafter.as_deref())
                .or_else(|| {
                    (activo == Some(false))
                        .then_some("MTPLX informa que el motor nativo no está activo.")
                })
                .or(Some("MTPLX informa que el drafter no está activo.")),
        )
    } else if activo.is_none() {
        (
            "desconocido",
            Some("MTPLX no confirma el estado del motor nativo."),
        )
    } else {
        ("correcto", None)
    };
    Some(json!({
        "estado": estado,
        "motivo": motivo,
        "motor_nativo": activo,
        "version_motor_nativo": version,
        "cobertura_rondas_pct": rondas,
        "modo_generacion": modo,
        "drafter_activo": drafter,
        "motivo_drafter_no_disponible": motivo_drafter,
        "motivo_vuelta_atras": decline,
    }))
}

fn motivo_vuelta_atras_mtplx(original: Option<&Value>) -> Option<String> {
    let texto = original
        .and_then(Value::as_str)
        .and_then(|s| texto_mtplx_seguro(s, 200))?;
    if ["warming", "key_new", "recording", "verifying"]
        .iter()
        .any(|transitorio| texto.eq_ignore_ascii_case(transitorio))
    {
        return None;
    }
    let minuscula = texto.to_ascii_lowercase();
    Some(match minuscula.as_str() {
        "block_draft_propose_compiled" => "MTPLX rechazó la propuesta del borrador especulativo compilado y volvió a la generación nativa.".into(),
        "block_draft_propose_eager" => "MTPLX rechazó la propuesta del borrador especulativo eager y volvió a la generación nativa.".into(),
        "block_draft_verify_compiled" => "MTPLX rechazó la verificación del borrador especulativo compilado y volvió a la generación nativa.".into(),
        "block_draft_verify_eager" => "MTPLX rechazó la verificación del borrador especulativo eager y volvió a la generación nativa.".into(),
        _ if codigo_motivo_mtplx_valido(&texto) => {
            format!("Vuelta atrás de MTPLX (código {texto})")
        }
        _ => texto,
    })
}

fn motivo_drafter_mtplx(original: Option<&Value>) -> Option<String> {
    original
        .and_then(Value::as_str)
        .and_then(|s| texto_mtplx_seguro(s, 200))
        .map(|texto| {
            if texto == "drafter_not_installed" {
                "El drafter auxiliar no está instalado.".to_owned()
            } else {
                texto
            }
        })
}

fn version_mtplx_valida(texto: &str) -> bool {
    let mut caracteres = texto.bytes();
    caracteres.next().is_some_and(|c| c.is_ascii_alphanumeric())
        && texto.len() <= 64
        && caracteres.all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'+' | b'-'))
}

fn modo_mtplx_valido(texto: &str) -> bool {
    !texto.is_empty()
        && texto.len() <= 48
        && texto
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
}

fn codigo_motivo_mtplx_valido(texto: &str) -> bool {
    let base = texto.strip_suffix(']').map_or(texto, |s| {
        s.rsplit_once('[')
            .filter(|(_, n)| !n.is_empty() && n.bytes().all(|c| c.is_ascii_digit()))
            .map_or(texto, |(base, _)| base)
    });
    !base.is_empty() && base.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_')
}

/// `str.isprintable()` de Python: los caracteres «Other» (`C*`, incluidas las categorías
/// privada y sin asignar) y los separadores (`Z*`) salvo el espacio ASCII U+0020 no son
/// imprimibles. `regex` trae las tablas de categorías Unicode (`\p{C}` y `\p{Z}`).
fn imprimible_py(caracter: char) -> bool {
    static NO_IMPRIMIBLE: LazyLock<Option<Regex>> =
        LazyLock::new(|| Regex::new(r"^[\p{C}\p{Z}]$").ok());
    if caracter == ' ' {
        return true;
    }
    let mut buffer = [0u8; 4];
    !NO_IMPRIMIBLE
        .as_ref()
        .is_some_and(|patron| patron.is_match(caracter.encode_utf8(&mut buffer)))
}

fn texto_mtplx_seguro(texto: &str, maximo: usize) -> Option<String> {
    let mut normalizado = String::new();
    let mut espacio = false;
    for caracter in texto.chars() {
        if !imprimible_py(caracter) {
            continue;
        }
        // Tras quitar lo no imprimible de Python solo queda el espacio ASCII como separador.
        if caracter == ' ' {
            espacio = !normalizado.is_empty();
        } else {
            if espacio {
                normalizado.push(' ');
                espacio = false;
            }
            normalizado.push(caracter);
        }
    }
    let normalizado: String = normalizado.chars().take(maximo).collect();
    (!normalizado.is_empty()).then_some(normalizado)
}

#[cfg(test)]
mod mtplx_pruebas {
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::net::TcpListener;

    use serde_json::{Value, json};

    use super::{constantes_json_py, normalizar_salud_mtplx, salud_mtplx, texto_mtplx_seguro};

    #[test]
    fn normaliza_la_salud_mtplx_y_redacta_el_motivo_transitorio() {
        let datos = json!({
            "native_engine_active": true,
            "native_engine_version": "3.0.0",
            "native_round_pct": 99.995,
            "top_decline_reason": "recording",
            "generation_mode": "mtp",
            "smode_runtime": {"block_drafter_active": true}
        });
        let salud = normalizar_salud_mtplx(&datos).expect("objeto MTPLX");
        assert_eq!(salud["estado"], "correcto");
        assert!(salud["motor_nativo"].as_bool().unwrap_or(false));
        assert_eq!(salud["modo_generacion"], "MTP");
        assert_eq!(salud["motivo_vuelta_atras"], Value::Null);
    }

    #[test]
    fn la_salud_mtplx_acepta_nan_e_infinity_como_json_loads() {
        let valido = r#"{"native_engine_active":true,"native_engine_version":"3.0.0","native_round_pct":99,"top_decline_reason":null,"generation_mode":"mtp","smode_runtime":{"block_drafter_active":true}}"#;
        // Un NaN o un infinito en un campo que el contrato no mira no invalida la respuesta en
        // Python; el centinela conserva tipo, no nulidad y veracidad.
        let con_extra = valido.replace(
            "\"generation_mode\":\"mtp\"",
            "\"generation_mode\":\"mtp\",\"extra\":NaN,\"otro\":-Infinity",
        );
        let datos = serde_json::from_slice::<Value>(&constantes_json_py(con_extra.as_bytes()))
            .expect("JSON con NaN e Infinity");
        let salud = normalizar_salud_mtplx(&datos).expect("objeto MTPLX");
        assert_eq!(salud["estado"], "correcto");
        // En un campo del contrato, Python lo lee y lo trata como campo ausente; Rust debe
        // responder lo mismo, no «no es JSON UTF-8 válido».
        for literal in ["NaN", "Infinity", "-Infinity"] {
            let texto = valido.replace(
                "\"native_round_pct\":99",
                &format!("\"native_round_pct\":{literal}"),
            );
            let datos = serde_json::from_slice::<Value>(&constantes_json_py(texto.as_bytes()))
                .expect("constante aceptada");
            let salud = normalizar_salud_mtplx(&datos).expect("objeto MTPLX");
            assert_eq!(salud["estado"], "desconocido", "{literal}");
            assert_eq!(
                salud["motivo"],
                "A la respuesta de MTPLX sobre su estado le faltan datos que da la versión 3.",
                "{literal}"
            );
            assert_eq!(salud["cobertura_rondas_pct"], Value::Null, "{literal}");
        }
        // Dentro de una cadena no es un constante: no se sustituye.
        let texto = valido.replace(
            "\"generation_mode\":\"mtp\"",
            "\"generation_mode\":\"mtp\",\"nota\":\"NaN Infinity\"",
        );
        let datos = serde_json::from_slice::<Value>(&constantes_json_py(texto.as_bytes()))
            .expect("cadena con NaN");
        assert_eq!(datos["nota"], "NaN Infinity");
    }

    #[test]
    fn el_saneado_mtplx_quita_lo_mismo_que_isprintable_de_python() {
        // Co (U+E000), Cn (U+0378), Cf (U+200B), Zs (U+00A0, U+3000) y Zl/Zp se eliminan como en
        // Python; el espacio ASCII se contrae y el resto se conserva.
        let texto = "fallo raro\u{00a0}con\u{3000}espacios\u{200b}\u{378}\u{e9}\u{e000} fin";
        assert_eq!(
            texto_mtplx_seguro(texto, 200).as_deref(),
            Some("fallo raroconespaciosé fin")
        );
        assert_eq!(
            texto_mtplx_seguro("a\u{2028}b\u{2029}c", 200).as_deref(),
            Some("abc")
        );
        assert_eq!(texto_mtplx_seguro(" \t\n ", 200), None);
    }

    #[test]
    fn consulta_el_health_del_motor_en_loopback() {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("listener local");
        let puerto = escucha.local_addr().expect("dirección local").port();
        let servidor = std::thread::spawn(move || {
            let (conexion, _) = escucha.accept().expect("conexión local");
            let mut lector = BufReader::new(conexion.try_clone().expect("clonar socket"));
            let mut solicitud = String::new();
            loop {
                let mut linea = String::new();
                lector.read_line(&mut linea).expect("cabecera HTTP");
                if linea.trim_end().is_empty() {
                    break;
                }
                if solicitud.is_empty() {
                    solicitud = linea;
                }
            }
            let cuerpo = br#"{"native_engine_active":true,"native_engine_version":"3.0.0","native_round_pct":99,"top_decline_reason":null,"generation_mode":"mtp","smode_runtime":{"block_drafter_active":true}}"#;
            let mut conexion = conexion;
            write!(
                conexion,
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                cuerpo.len()
            )
            .expect("cabeceras HTTP");
            conexion.write_all(cuerpo).expect("cuerpo HTTP");
            solicitud
        });
        let salud = salud_mtplx(puerto);
        let solicitud = servidor.join().expect("servidor termina");
        assert!(solicitud.starts_with("GET /health "));
        assert_eq!(salud["estado"], "correcto");
    }

    #[test]
    fn salud_mtplx_no_sigue_redirecciones_ni_envia_autorizacion() {
        use std::io::ErrorKind;

        let destino = TcpListener::bind("127.0.0.1:0").expect("destino local");
        destino
            .set_nonblocking(true)
            .expect("destino no bloqueante");
        let puerto_destino = destino.local_addr().expect("puerto destino").port();
        let escucha = TcpListener::bind("127.0.0.1:0").expect("listener local");
        let puerto = escucha.local_addr().expect("dirección local").port();
        let servidor = std::thread::spawn(move || {
            let (mut conexion, _) = escucha.accept().expect("conexión local");
            let mut lector = BufReader::new(conexion.try_clone().expect("clonar socket"));
            let mut solicitud = String::new();
            loop {
                let mut linea = String::new();
                lector.read_line(&mut linea).expect("cabecera HTTP");
                if linea.trim_end().is_empty() {
                    break;
                }
                solicitud.push_str(&linea);
            }
            write!(
                conexion,
                "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:{puerto_destino}/health\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            )
            .expect("respuesta de redirección");
            solicitud
        });

        let salud = salud_mtplx(puerto);
        let solicitud = servidor.join().expect("servidor termina");
        assert!(solicitud.starts_with("GET /health "));
        assert!(!solicitud.to_ascii_lowercase().contains("authorization:"));
        assert!(
            salud["motivo"]
                .as_str()
                .is_some_and(|motivo| motivo.contains("(HTTP 302)"))
        );
        assert!(matches!(destino.accept(), Err(error) if error.kind() == ErrorKind::WouldBlock));
    }

    #[test]
    fn salud_mtplx_rechaza_respuestas_mayores_de_64_kib() {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("listener local");
        let puerto = escucha.local_addr().expect("dirección local").port();
        let servidor = std::thread::spawn(move || {
            let (mut conexion, _) = escucha.accept().expect("conexión local");
            let mut lector = BufReader::new(conexion.try_clone().expect("clonar socket"));
            loop {
                let mut linea = String::new();
                lector.read_line(&mut linea).expect("cabecera HTTP");
                if linea.trim_end().is_empty() {
                    break;
                }
            }
            let cuerpo = vec![b' '; 65_537];
            write!(
                conexion,
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                cuerpo.len()
            )
            .expect("cabeceras HTTP");
            conexion.write_all(&cuerpo).expect("cuerpo HTTP");
        });

        let salud = salud_mtplx(puerto);
        servidor.join().expect("servidor termina");
        assert_eq!(
            salud["motivo"],
            "La respuesta de MTPLX sobre su estado supera el límite permitido."
        );
    }
}

/// Lo que el gestor sabe de su instancia al crearse.
pub(super) struct Instancia<'a> {
    /// `INSTANCIA`.
    pub(super) nombre: &'a str,
    /// `LOGFILE`.
    pub(super) registro: PathBuf,
    /// `LOG_BACKEND`: la salida del backend.
    pub(super) registro_backend: PathBuf,
    /// `PUERTO_BACKEND`: donde escucha el backend (`puerto_activo` sin servidores externos).
    pub(super) puerto_backend: u16,
    /// `_AJUSTES_INSTANCIA`: los ajustes efectivos de la instancia ([`super::ajustes`]).
    pub(super) ajustes: Map<String, Value>,
    /// Las demás instancias de `INSTANCIAS`, en su orden.
    pub(super) hermanas: Vec<Hermana>,
}

/// Otra instancia de `INSTANCIAS`: la que tiene un modelo cargado se reconoce por el puerto de su
/// backend (`instancia_de`), y se le pide que lo suelte en el de su gestor (`soltar_hermano`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Hermana {
    pub(super) nombre: String,
    /// `INSTANCIAS[nombre]["puerto"]`: el de su gestor.
    pub(super) puerto: u16,
    /// `INSTANCIAS[nombre]["backend"]`.
    pub(super) backend: u16,
}

/// El gestor de una instancia.
pub(super) struct Gestor {
    instancia: String,
    rutas: RutasBrida,
    /// `LOG_BACKEND`.
    registro_backend: PathBuf,
    /// `PUERTO_BACKEND`.
    puerto_backend: u16,
    /// Las demás instancias ([`Hermana`]).
    hermanas: Vec<Hermana>,
    /// `self.lock`: lo toman las operaciones que cambian el backend (`/descargar`) y la cuenta de
    /// peticiones en vuelo. `/health` y `/v1/models` no lo toman, como en el original; el estado
    /// lo protege aparte un cerrojo de vida corta.
    operacion: Mutex<()>,
    /// Si un hilo ya espera a que acabe la operación en curso para programar la descarga: con uno basta.
    por_programar: AtomicBool,
    /// `LOGFILE`.
    registro: PathBuf,
    home: PathBuf,
    /// `GRACIA` y `GRACIA_SIN_ENVOLTORIO`.
    gracia: Gracia,
    /// `_AJUSTES_INSTANCIA`.
    ajustes: Map<String, Value>,
    estado: Mutex<Estado>,
    /// Avisa al hilo del temporizador de que lo cancelaron o reprogramaron.
    cambio: Condvar,
    /// `gestor.kv`.
    kv: PresupuestoKV,
    respuestas: Arc<Respuestas>,
    /// Los servidores dedicados que usa la instancia.
    dedicados: Dedicados,
    /// `ACTIVAS`: los chats en curso.
    activas: Activas,
    /// `_pid_por_puerto`: el proceso que hay tras cada puerto de cliente (0 si ninguno:
    /// el original guarda `None`, que trata igual que un 0).
    pid_por_puerto: Mutex<HashMap<u16, i64>>,
    /// `_ULTIMA_HUELLA`: cuándo midió `capacidad` cada modelo por última vez.
    para_huella: Espaciado,
}

/// Lo que cambia mientras el servidor vive.
struct Estado {
    catalogo: Map<String, Value>,
    /// `_mtime_catalogo`.
    marca: f64,
    /// `en_vuelo`: las peticiones `POST` que se están sirviendo.
    en_vuelo: u64,
    /// `sesiones`: las conexiones abiertas al socket de sesión.
    sesiones: u64,
    /// `parando`: el servidor recibió el `SIGTERM`.
    parando: bool,
    /// La descarga por inactividad programada.
    temporizador: inactividad::Temporizador,
    /// `backend_pid`: el hijo que arrancó este gestor.
    backend: Option<Child>,
    /// `backend_modelo`.
    modelo: Option<String>,
    /// `consumo_backend`: lo que creció el wired al cargar el último modelo; `None` hasta la primera
    /// carga o si faltó alguna medida. No se borra al parar.
    consumo: Option<f64>,
    /// `backend_etiqueta`: con qué quedó servido el último modelo (`mlx-serve`, `respaldo
    /// llamacpp`…). No se borra al parar.
    etiqueta: Option<String>,
    /// `causa_respaldo`: por qué el último modelo quedó servido con su respaldo.
    causa_respaldo: Option<&'static str>,
    /// `ruta_salud`: la del motor que sirve ahora (uzu no tiene `/health`).
    ruta_salud: &'static str,
    /// `contexto_efectivo`, `paralelismo_efectivo` y `contexto_aviso`: lo que dejaron los ajustes
    /// de la instancia al arrancar el último modelo. No se borran al parar.
    efectivo: Efectivo,
}

impl Estado {
    /// `motor_activo()`: el motor que sirve ahora y, si no es el elegido porque quien arrancó fue el
    /// respaldo, por qué.
    fn motor_activo(&self) -> (Option<Value>, Option<&'static str>) {
        let elegido = self
            .modelo
            .as_ref()
            .and_then(|id| self.catalogo.get(id))
            .and_then(Value::as_object)
            .and_then(|spec| {
                spec.get("motor_elegido")
                    .filter(|m| json_py::verdadero(Some(m)))
                    .or_else(|| spec.get("motor"))
            });
        let respaldo = self
            .modelo
            .as_ref()
            .and(self.etiqueta.as_deref())
            .and_then(|e| e.strip_prefix("respaldo "));
        let Some(motor) = respaldo else {
            return (elegido.cloned(), None);
        };
        let motor = motor.strip_suffix(" (versión anterior)").unwrap_or(motor);
        let igual = motor == elegido.and_then(Value::as_str).unwrap_or("llamacpp");
        (Some(motor.into()), self.causa_respaldo.filter(|_| !igual))
    }
}

/// Lo que los ajustes de la instancia dejaron al arrancar el último modelo, para `/health`.
#[derive(Default)]
struct Efectivo {
    contexto: Option<i64>,
    paralelismo: Option<i64>,
    aviso: Option<String>,
}

impl Gestor {
    /// `Gestor()`: crea la carpeta de la instancia, lee el catálogo y anota en el registro lo que no
    /// pudo leer. `None`, sin efectos, si el original lanzaría al importarse o si el catálogo trae
    /// algo que esta versión aún no lee o no lista como él.
    pub(super) fn nuevo(
        rutas: &RutasBrida,
        home: &Path,
        instancia: Instancia<'_>,
        gracia: Gracia,
    ) -> Option<Self> {
        let Instancia {
            nombre: instancia,
            registro,
            registro_backend,
            puerto_backend,
            ajustes,
            hermanas,
        } = instancia;
        let Lectura::Leido { catalogo, avisos } = importar::leer_catalogo(rutas, home) else {
            return None;
        };
        if let Err(Fallo::NoPortado(_)) = chat(&catalogo) {
            return None;
        }
        // Una modalidad solo se reenvía a su servidor ([`super::proxy`]): nunca se arranca aquí. Los
        // modelos con servidor dedicado los atiende el chat sin tocar el backend ([`super::dedicado`]).
        if catalogo
            .values()
            .any(|entrada| sin_portar_salvo_dedicado(entrada) && !es_modalidad(entrada))
        {
            return None;
        }
        // El original crea la carpeta de la instancia al importarse.
        if let Some(carpeta) = registro.parent() {
            let _ = std::fs::create_dir_all(carpeta);
        }
        let gestor = Self {
            instancia: instancia.to_owned(),
            rutas: rutas.clone(),
            registro_backend,
            puerto_backend,
            hermanas,
            operacion: Mutex::new(()),
            por_programar: AtomicBool::new(false),
            registro,
            home: home.to_owned(),
            gracia,
            ajustes,
            estado: Mutex::new(Estado {
                catalogo,
                marca: 0.0,
                en_vuelo: 0,
                sesiones: 0,
                parando: false,
                temporizador: inactividad::Temporizador::default(),
                backend: None,
                modelo: None,
                consumo: None,
                etiqueta: None,
                causa_respaldo: None,
                ruta_salud: "/health",
                efectivo: Efectivo::default(),
            }),
            cambio: Condvar::new(),
            kv: PresupuestoKV::default(),
            respuestas: Arc::default(),
            dedicados: Dedicados::default(),
            activas: Activas::default(),
            pid_por_puerto: Mutex::new(HashMap::new()),
            para_huella: Espaciado::default(),
        };
        for aviso in avisos {
            gestor.log(&aviso);
        }
        gestor.bloquear().marca = marca_del_catalogo(rutas, home);
        Some(gestor)
    }

    fn bloquear(&self) -> MutexGuard<'_, Estado> {
        self.estado
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// `with self.lock`: el cerrojo de las operaciones que cambian el backend.
    pub(super) fn operar(&self) -> MutexGuard<'_, ()> {
        self.operacion
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// [`Self::operar`] si nadie lo tiene.
    pub(super) fn operar_si_nadie(&self) -> Option<MutexGuard<'_, ()>> {
        match self.operacion.try_lock() {
            Ok(operacion) => Some(operacion),
            Err(TryLockError::Poisoned(envenenado)) => Some(envenenado.into_inner()),
            Err(TryLockError::WouldBlock) => None,
        }
    }

    pub(super) fn instancia(&self) -> &str {
        &self.instancia
    }

    pub(super) const fn rutas(&self) -> &RutasBrida {
        &self.rutas
    }

    pub(super) fn home(&self) -> &Path {
        &self.home
    }

    pub(super) fn registro_backend(&self) -> &Path {
        &self.registro_backend
    }

    pub(super) const fn puerto_backend(&self) -> u16 {
        self.puerto_backend
    }

    /// Las demás instancias, con los puertos que tienen ahora: pueden mudarse mientras esta sigue.
    pub(super) fn hermanas(&self) -> Vec<Hermana> {
        let registro = puertos_gestores::leer(&self.home);
        self.hermanas
            .iter()
            .map(|hermana| {
                let (puerto, backend) = puertos_gestores::par(registro.get(&hermana.nombre))
                    .unwrap_or((hermana.puerto, hermana.backend));
                Hermana {
                    nombre: hermana.nombre.clone(),
                    puerto,
                    backend,
                }
            })
            .collect()
    }

    pub(super) const fn kv(&self) -> &PresupuestoKV {
        &self.kv
    }

    /// Lo que responde ahora cada modelo a las peticiones de esta instancia.
    pub(super) const fn respuestas(&self) -> &Arc<Respuestas> {
        &self.respuestas
    }

    /// Los servidores dedicados que usa la instancia.
    pub(super) const fn dedicados(&self) -> &Dedicados {
        &self.dedicados
    }

    /// `_ULTIMA_HUELLA`.
    pub(super) const fn huellas(&self) -> &Espaciado {
        &self.para_huella
    }

    /// `ACTIVAS`.
    pub(super) const fn activas(&self) -> &Activas {
        &self.activas
    }

    /// `_pid_por_puerto.get(puerto)`: `None` si aún no se miró ese puerto de cliente.
    pub(super) fn pid_de_puerto(&self, puerto: u16) -> Option<i64> {
        self.pid_por_puerto
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .get(&puerto)
            .copied()
    }

    /// `_pid_por_puerto[puerto] = pid`, que se vacía antes si ya pasa de 512.
    pub(super) fn anotar_pid_de_puerto(&self, puerto: u16, pid: i64) {
        let mut puertos = self
            .pid_por_puerto
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if puertos.len() > 512 {
            puertos.clear();
        }
        puertos.insert(puerto, pid);
    }

    /// El registro de la instancia, para quien escribe en él (`log`).
    pub(super) fn registro(&self) -> Registro<'_> {
        Registro {
            instancia: &self.instancia,
            archivo: self.registro.clone(),
            rutas: self.rutas(),
        }
    }

    /// `log(msg)` en el registro de la instancia.
    pub(super) fn log(&self, mensaje: &str) {
        self.registro().log(mensaje);
    }

    /// `registrar_error_cierre(accion, error)`: anota el fallo de un socket salvo las carreras
    /// normales de una desconexión.
    pub(super) fn registrar_error_cierre(&self, accion: &str, error: &std::io::Error) {
        let esperados = [
            libc::EBADF,
            libc::EPIPE,
            libc::ECONNRESET,
            libc::ECONNABORTED,
            libc::ENOTCONN,
        ];
        let clase = super::proxy::clase_io(error);
        if matches!(
            clase,
            "BrokenPipeError" | "ConnectionResetError" | "ConnectionAbortedError"
        ) || error.raw_os_error().is_some_and(|n| esperados.contains(&n))
        {
            return;
        }
        let texto = super::proxy::errno_py(error);
        self.log(&format!("{accion}: {clase}: {texto}"));
    }

    /// El catálogo tal como está ahora (sin releerlo).
    pub(super) fn catalogo(&self) -> Map<String, Value> {
        self.bloquear().catalogo.clone()
    }

    /// El puerto del servidor compartido de `ident` en el catálogo, ya releído si cambió
    /// (`puerto_dedicado`). Si no se puede releer vale el que había.
    pub(super) fn puerto_dedicado(&self, ident: &str) -> Option<u16> {
        let _ = self.refrescar();
        let estado = self.bloquear();
        let puerto = estado
            .catalogo
            .get(ident)?
            .get("compartido")?
            .get("puerto")?;
        puerto
            .as_u64()
            .and_then(|p| u16::try_from(p).ok())
            .filter(|p| *p != 0)
    }

    /// Si a `ident` lo sirve un servidor que no es el backend de la instancia.
    fn es_dedicado(&self, ident: &str) -> bool {
        match self.bloquear().catalogo.get(ident) {
            Some(Value::Object(spec)) => Dedicado::de_spec(spec).is_ok_and(|d| d.is_some()),
            _ => false,
        }
    }

    /// `refrescar_catalogo()`: relee si cambió el `mtime` del catálogo, del de modalidades o del registro de puertos. Si la
    /// lectura no trae ningún modelo se conserva el anterior, pero la marca avanza igual.
    pub(super) fn refrescar(&self) -> Result<(), Fallo> {
        let marca = marca_del_catalogo(&self.rutas, &self.home);
        let mut estado = self.bloquear();
        #[expect(
            clippy::float_cmp,
            reason = "`m and m != self._mtime_catalogo` compara los flotantes tal cual"
        )]
        if marca == 0.0 || marca == estado.marca {
            return Ok(());
        }
        let (catalogo, avisos) = match importar::leer_catalogo(&self.rutas, &self.home) {
            Lectura::Leido { catalogo, avisos } => (catalogo, avisos),
            Lectura::Lanza(motivo) => return Err(Fallo::Lanza(motivo)),
            Lectura::NoPortado(motivo) => return Err(Fallo::NoPortado(motivo)),
        };
        for aviso in &avisos {
            self.log(aviso);
        }
        if !catalogo.is_empty() {
            let cuantos = catalogo.len();
            estado.catalogo = catalogo;
            self.log(&format!("catálogo recargado: {cuantos} modelos"));
        }
        estado.marca = marca;
        Ok(())
    }

    /// `/v1/models`: los modelos de chat del catálogo, ordenados, tras releerlo si cambió.
    pub(super) fn modelos(&self) -> Result<Value, Fallo> {
        self.refrescar()?;
        let estado = self.bloquear();
        let datos = chat(&estado.catalogo)?
            .into_iter()
            .map(|(ident, nombre)| {
                json!({
                    "id": ident,
                    "object": "model",
                    "display_name": nombre,
                    "owned_by": "mcode-servidor",
                })
            })
            .collect::<Vec<Value>>();
        Ok(json!({"object": "list", "data": datos}))
    }

    /// `/health`: el estado de la instancia: el modelo cargado, las sesiones y la caché KV vacía; `ttl_s` es la gracia. El contexto efectivo solo lo fijan los ajustes de la
    /// instancia, con los que esta versión aún no arranca nada.
    pub(super) fn salud(&self) -> Value {
        let (modelo, (motor, causa), sesiones, en_vuelo, efectivo) = {
            let estado = self.bloquear();
            let Efectivo {
                contexto,
                paralelismo,
                aviso,
            } = &estado.efectivo;
            let efectivo = (*contexto, *paralelismo, aviso.clone());
            let modelo = estado.modelo.clone();
            (
                modelo,
                estado.motor_activo(),
                estado.sesiones,
                estado.en_vuelo,
                efectivo,
            )
        };
        let mut datos = Map::new();
        datos.insert("status".into(), "ok".into());
        datos.insert("instancia".into(), self.instancia.clone().into());
        datos.insert("modelo".into(), modelo.into());
        datos.insert("motor".into(), motor.clone().unwrap_or(Value::Null));
        datos.insert("sesiones".into(), sesiones.into());
        datos.insert("en_vuelo".into(), en_vuelo.into());
        datos.insert("kv".into(), self.kv.estado());
        let respuestas = self.respuestas.todas();
        datos.insert("respuestas".into(), respuestas.clone().into());
        if let Some(causa) = causa {
            datos.insert("motor_causa".into(), causa.into());
        }
        if motor.as_ref().and_then(Value::as_str) == Some("mtplx") {
            datos.insert("salud_mtplx".into(), salud_mtplx(self.puerto_backend));
        }
        // De ellas, las de los servidores dedicados, para la app y la barra: `modelo` no las dice.
        let dedicados: Map<String, Value> = respuestas
            .into_iter()
            .filter(|(ident, _)| self.es_dedicado(ident))
            .collect();
        if !dedicados.is_empty() {
            datos.insert("dedicados_en_vuelo".into(), dedicados.into());
        }
        let (contexto, paralelismo, aviso) = efectivo;
        if let Some(contexto) = contexto {
            datos.insert("contexto".into(), contexto.into());
        }
        if let Some(paralelismo) = paralelismo {
            datos.insert("paralelismo".into(), paralelismo.into());
        }
        datos.insert("ttl_s".into(), self.gracia.ttl.clone());
        if let Some(aviso) = aviso.filter(|a| !a.is_empty()) {
            datos.insert("contexto_aviso".into(), aviso.into());
        }
        Value::Object(datos)
    }

    /// `_AJUSTES_INSTANCIA`.
    pub(super) const fn ajustes(&self) -> &Map<String, Value> {
        &self.ajustes
    }

    /// `GRACIA`, como la enseña `/health`.
    pub(super) const fn ttl(&self) -> &Value {
        &self.gracia.ttl
    }

    /// Lo que `comando_backend` fija al aplicar los ajustes de la instancia.
    pub(super) fn fijar_efectivo(
        &self,
        contexto: Option<i64>,
        paralelismo: i64,
        aviso: Option<String>,
    ) {
        self.bloquear().efectivo = Efectivo {
            contexto,
            paralelismo: Some(paralelismo),
            aviso,
        };
    }
}

impl Gestor {
    /// `/descargar`: suelta el modelo cargado ya, sin esperar a la gracia. Con `si_ocioso=1` en
    /// cualquier parte de la ruta y una respuesta suya en curso, responde 409 sin tocar nada: que la
    /// instancia atienda otras cosas no lo ocupa. Devuelve el código y el cuerpo. Cancela la descarga
    /// por inactividad programada.
    pub(super) fn descargar(&self, ruta: &str) -> (u16, Value) {
        let antes = {
            let _operacion = self.operar();
            let modelo = self.modelo();
            let respondiendo = |m: &String| self.respuestas.de(m) > 0;
            if ruta.contains("si_ocioso=1") && modelo.as_ref().is_some_and(respondiendo) {
                let cuerpo = json!({"ocupado": modelo, "instancia": self.instancia});
                return (409, cuerpo);
            }
            self.cancelar();
            self.parar_backend();
            modelo
        };
        self.log(&format!(
            "descarga pedida a mano ({})",
            antes.as_deref().unwrap_or("nada cargado")
        ));
        (200, json!({"descargado": antes}))
    }

    /// `gestor.en_vuelo += 1`, hasta que se suelta la guarda (el `finally` de `do_POST`). Sin el cerrojo de operación,
    /// que retiene quien carga un modelo: la petición puede ser para otro, ya encendido.
    pub(super) fn en_vuelo(&self) -> EnVuelo<'_> {
        self.bloquear().en_vuelo += 1;
        EnVuelo(self)
    }
}

/// El backend: si vive, su salud y su parada.
impl Gestor {
    /// `backend_vivo()`: si el hijo sigue vivo (y lo recoge si murió, como `proceso_vivo`). Si
    /// murió, olvida el backend y su modelo.
    pub(super) fn backend_vivo(&self) -> bool {
        let mut estado = self.bloquear();
        let Some(hijo) = estado.backend.as_mut() else {
            return false;
        };
        if matches!(hijo.try_wait(), Ok(None)) {
            return true;
        }
        drop(estado);
        self.olvidar_backend();
        false
    }

    /// El modelo que sirve el backend (`backend_modelo`).
    pub(super) fn modelo(&self) -> Option<String> {
        self.bloquear().modelo.clone()
    }

    /// `consumo_backend`, que sobrevive a la parada (`getattr(self, "consumo_backend", None)`).
    pub(super) fn consumo(&self) -> Option<f64> {
        self.bloquear().consumo
    }

    /// `self.ruta_salud = modalidades.ruta_salud(motor)` al arrancar un motor.
    pub(super) fn fijar_ruta_salud(&self, ruta: &'static str) {
        self.bloquear().ruta_salud = ruta;
    }

    /// El PID del hijo, si lo hay (`backend_pid`).
    pub(super) fn pid(&self) -> Option<u32> {
        self.bloquear().backend.as_ref().map(Child::id)
    }

    /// Guarda el hijo recién arrancado (`self.backend_pid = popen_backend(…).pid`).
    pub(super) fn arrancado(&self, hijo: Child) {
        self.bloquear().backend = Some(hijo);
    }

    /// `salud_backend()`: si la ruta de salud del motor responde 200 en 3 s.
    pub(super) fn salud_backend(&self) -> bool {
        let ruta = self.bloquear().ruta_salud;
        http_local::responde_200(self.puerto_backend, ruta, Duration::from_secs(3))
    }

    /// `ya_estaba(ident)`: el modelo ya está servido. Quien llama lo pararía si no: al que está respondiendo a otra
    /// petición no se le para por tardar en decir su salud, y a uno que calla se le insiste [`INSISTIR`].
    pub(super) fn ya_estaba(&self, ident: &str) -> bool {
        if !self.backend_vivo() || self.modelo().as_deref() != Some(ident) {
            return false;
        }
        let ruta = self.bloquear().ruta_salud;
        let fin = Instant::now() + INSISTIR;
        loop {
            match http_local::preguntar(self.puerto_backend, ruta, Duration::from_secs(3)) {
                Contacto::Atiende(_) => return true,
                Contacto::Nadie => return false,
                Contacto::Tarda if self.respuestas.de(ident) > 0 => return true,
                Contacto::Tarda if Instant::now() >= fin || !self.backend_vivo() => return false,
                Contacto::Tarda => std::thread::sleep(Duration::from_millis(500)),
            }
        }
    }

    /// `os.kill(pid, señal)` al hijo. Falso, como el `OSError` del original, si ya no existe: un
    /// hijo que se recoge aquí no recibe la señal (su PID podría ser ya de otro proceso).
    fn senal(&self, senal: libc::c_int) -> bool {
        let mut estado = self.bloquear();
        let Some(hijo) = estado.backend.as_mut() else {
            return false;
        };
        if !matches!(hijo.try_wait(), Ok(None)) {
            return false;
        }
        let Ok(pid) = libc::pid_t::try_from(hijo.id()) else {
            return false;
        };
        // SAFETY: `pid` es el de un hijo propio que aún no se ha recogido, así que no puede ser de
        // otro proceso; la señal es una constante.
        unsafe { libc::kill(pid, senal) == 0 }
    }

    /// Hasta `cuartos` vueltas de un cuarto de segundo a que el hijo muera; al final, si murió.
    fn esperar_muerte(&self, cuartos: u32) -> bool {
        for _ in 0..cuartos {
            if !self.backend_vivo() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        !self.backend_vivo()
    }

    fn olvidar_backend(&self) {
        let mut estado = self.bloquear();
        estado.backend = None;
        estado.modelo = None;
        drop(estado);
        super::atado::soltar_acabados();
        self.avisar_cambio_de_modelo("modelo-descargado");
    }

    /// `avisar_cambio_de_modelo(origen)`: un modelo ya responde o ya no está, y la app y la barra lo
    /// releen al momento. Es una señal: si no se puede publicar, la carga sigue igual.
    pub(super) fn avisar_cambio_de_modelo(&self, origen: &str) {
        let _ = panel::avisar(self.rutas(), origen);
    }

    /// `parar_backend()`: SIGTERM, un segundo SIGTERM (llama-server lo atiende en el acto) y, en
    /// último caso, SIGKILL, siempre al hijo propio y nunca a su grupo. Quien llama tiene el cerrojo
    /// de operación.
    pub(super) fn parar_backend(&self) {
        let Some(pid) = self.bloquear().backend.as_ref().map(Child::id) else {
            return;
        };
        self.log(&format!("parando el backend (pid {pid})"));
        if !self.senal(libc::SIGTERM) || self.esperar_muerte(12) {
            self.olvidar_backend();
            return;
        }
        self.senal(libc::SIGTERM);
        if self.esperar_muerte(32) {
            self.log("salió con el segundo SIGTERM");
            self.olvidar_backend();
            return;
        }
        self.log("no murió con dos SIGTERM; SIGKILL");
        self.senal(libc::SIGKILL);
        for _ in 0..20 {
            if !self.backend_vivo() {
                break;
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        self.olvidar_backend();
    }

    /// Lo que anota `_asegurar_backend` cuando el modelo queda listo con `etiqueta`.
    pub(super) fn listo(
        &self,
        ident: &str,
        (etiqueta, causa_respaldo): (&str, &'static str),
        consumo: Option<f64>,
    ) {
        let mut estado = self.bloquear();
        estado.causa_respaldo = etiqueta.starts_with("respaldo").then_some(causa_respaldo);
        estado.modelo = Some(ident.to_owned());
        estado.etiqueta = Some(etiqueta.to_owned());
        estado.consumo = consumo;
        drop(estado);
        self.avisar_cambio_de_modelo("modelo-cargado");
    }

    /// Si el último modelo quedó servido con una etiqueta que empieza por `prefijo`
    /// (`(backend_etiqueta or "").startswith(prefijo)`).
    pub(super) fn etiqueta_empieza(&self, prefijo: &str) -> bool {
        self.bloquear()
            .etiqueta
            .as_deref()
            .is_some_and(|e| e.starts_with(prefijo))
    }
}

/// `INSISTIR_S`: lo que se insiste al modelo propio que no contesta antes de darlo por colgado y volver a cargarlo.
const INSISTIR: Duration = Duration::from_secs(30);

/// Una petición `POST` en vuelo; al soltarse la descuenta.
pub(super) struct EnVuelo<'g>(&'g Gestor);

impl Drop for EnVuelo<'_> {
    fn drop(&mut self) {
        let mut estado = self.0.bloquear();
        estado.en_vuelo = estado.en_vuelo.saturating_sub(1);
    }
}

/// `modalidades.solo_chat(catalogo)` ordenado, con el `display_name` de cada id. Lanza como el
/// original con una entrada que no es un objeto; no se resuelve aquí el título de un id que no
/// es ASCII.
fn chat(catalogo: &Map<String, Value>) -> Result<Vec<(&str, String)>, Fallo> {
    let mut idents = Vec::new();
    for (ident, entrada) in catalogo {
        let Value::Object(campos) = entrada else {
            let tipo = importar::tipo_py(entrada);
            return Err(Fallo::Lanza(format!(
                "AttributeError: {tipo} object has no attribute 'get'"
            )));
        };
        if !json_py::verdadero(campos.get("modalidad")) {
            idents.push(ident.as_str());
        }
    }
    idents.sort_unstable();
    idents
        .into_iter()
        .map(|ident| {
            titulo_ascii(&ident.replace('-', " "))
                .map(|nombre| (ident, nombre))
                .ok_or(Fallo::NoPortado("un id de modelo que no es ASCII"))
        })
        .collect()
}

/// `spec.get("modalidad")` verdadero en una entrada que es un objeto: el proxy la reenvía a su servidor
/// sin pasar por `asegurar_backend`, así que lo que [`sin_portar_al_arrancar`] mira no le afecta.
pub(super) fn es_modalidad(entrada: &Value) -> bool {
    matches!(entrada, Value::Object(spec) if json_py::verdadero(spec.get("modalidad")))
}

/// Las formas de servir que esta versión aún no reproduce al asegurar un modelo: las de
/// [`sin_portar_salvo_dedicado`] y los servidores dedicados (los externos, los compartidos y los de
/// LM Studio), que solo el chat atiende ([`super::dedicado`]); el resto de rutas responde a la
/// petición que los pida el 502 de lo que no se resuelve aquí.
pub(super) fn sin_portar_al_arrancar(entrada: &Value) -> bool {
    let Value::Object(spec) = entrada else {
        return false;
    };
    sin_portar_salvo_dedicado(entrada)
        || json_py::verdadero(spec.get("compartido"))
        || json_py::verdadero(spec.get("proxy_externo"))
        || spec.get("motor").and_then(Value::as_str) == Some("externo")
}

/// Lo que hace derivar entero al servidor de Rust al arrancar si está en el catálogo: las formas de servir que esta
/// versión aún no reproduce (un `puerto_proxy` sin `proxy_externo`, al que el original reenvía las peticiones de un
/// modelo que carga como propio, y un respaldo que no es un objeto). Con el servidor en marcha, una relectura que las
/// traiga responde el 502 de lo que no se resuelve aquí a la petición que las pida. Las versiones `anterior` de un
/// runtime ya no derivan, y LM Studio tampoco.
pub(super) fn sin_portar_salvo_dedicado(entrada: &Value) -> bool {
    let Value::Object(spec) = entrada else {
        return false;
    };
    let respaldo = spec
        .get("respaldo")
        .filter(|r| json_py::verdadero(Some(r)))
        .is_some_and(|r| !r.is_object());
    let solo_puerto = json_py::verdadero(spec.get("puerto_proxy"))
        && !json_py::verdadero(spec.get("proxy_externo"));
    solo_puerto || respaldo
}

/// `Gestor._mtime()`: el mayor `mtime` del catálogo, del de modalidades y del registro de puertos, como
/// `os.path.getmtime` (un flotante); 0 si no existe ninguno.
fn marca_del_catalogo(rutas: &RutasBrida, home: &Path) -> f64 {
    [
        home.join(".minimax/modelos-locales.json"),
        home.join(".config/modelos-locales/modalidades.json"),
        PathBuf::from(rutas.servicios()),
    ]
    .iter()
    .filter_map(|r| std::fs::metadata(r).ok()?.modified().ok())
    .map(segundos)
    .fold(0.0, f64::max)
}

/// Los segundos desde 1970 de una fecha, también anterior a 1970.
fn segundos(fecha: SystemTime) -> f64 {
    match fecha.duration_since(UNIX_EPOCH) {
        Ok(despues) => despues.as_secs_f64(),
        Err(antes) => -antes.duration().as_secs_f64(),
    }
}

/// `texto.title()` de Python para un texto ASCII: mayúscula tras lo que no es letra y minúscula
/// tras una letra. `None` si no es ASCII (Python aplica el título de Unicode).
fn titulo_ascii(texto: &str) -> Option<String> {
    texto.is_ascii().then(|| {
        let mut tras_letra = false;
        texto
            .chars()
            .map(|c| {
                let nuevo = if tras_letra {
                    c.to_ascii_lowercase()
                } else {
                    c.to_ascii_uppercase()
                };
                tras_letra = c.is_ascii_alphabetic();
                nuevo
            })
            .collect()
    })
}

#[cfg(test)]
mod pruebas {
    use super::titulo_ascii;

    #[test]
    fn titulo_como_python() {
        assert_eq!(titulo_ascii("qwen3 8b").as_deref(), Some("Qwen3 8B"));
        assert_eq!(
            titulo_ascii("it's GLM 4.5").as_deref(),
            Some("It'S Glm 4.5")
        );
        assert_eq!(titulo_ascii("ñ"), None);
    }
}
