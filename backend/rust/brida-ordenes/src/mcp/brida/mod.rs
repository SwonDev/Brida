//! `brida_mcp` (`App/mcp/brida_mcp`): el servidor MCP del Asistente y la decisión firmada de sus
//! confirmaciones.
//!
//! `confirmar <id> aprobar|cancelar` lo lanza la app con la firma de la decisión por la entrada
//! estándar, nunca como argumento. Sin una firma válida de la clave de la app no se decide nada, y
//! cada intento rechazado queda en la auditoría.

mod areas;
mod auditoria;
mod confirmaciones;
mod contrato;
mod firma;
mod herramientas;
mod marcas;
mod modelos_control;
mod nucleo;
mod procedencia;
mod redaccion;
mod referencias;
mod saneado;
mod servidor;

use std::io::{self, Read as _, Write as _};
use std::path::PathBuf;
use std::process::ExitCode;
use std::rc::Rc;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use brida_nucleo::idioma::codigo_locale;
use brida_nucleo::json_py::{self, texto_py, verdadero};
use serde_json::{Map, Value};

use areas::Areas;
use auditoria::{Auditoria, Evento};
use confirmaciones::{Confirmaciones, Fallo, ORIGEN_APP, VARIABLE_SESION, firma_accion_valida};
use herramientas::{Abrir, abrir_enlace, construir_catalogo, validar_catalogo};
use marcas::{Marca, Marcas, VARIABLE_MARCAS};
use modelos_control::ModelosControl;
use nucleo::{Causa, Invocador};
use procedencia::Procedencia;
use referencias::Referencias;
use servidor::{Servidor, VARIABLE_HERRAMIENTAS_PERSONA, bucle, herramientas_permitidas};

/// `time.time()`.
pub(super) type Reloj = Arc<dyn Fn() -> f64 + Send + Sync>;
/// `secrets.token_urlsafe(16)`: el id de una confirmación nueva.
pub(super) type GeneradorId = Arc<dyn Fn() -> io::Result<String> + Send + Sync>;

/// Lo que cambia entre la orden real y la diferencial: el reloj y los ids.
#[derive(Clone)]
pub(super) struct Deps {
    pub(super) ahora: Reloj,
    pub(super) nuevo_id: GeneradorId,
}

impl std::fmt::Debug for Deps {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Deps").finish_non_exhaustive()
    }
}

impl Deps {
    /// El reloj del sistema y 16 bytes de `/dev/urandom` en base64 de URL sin relleno.
    pub(super) fn reales() -> Self {
        Self {
            ahora: Arc::new(|| {
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map_or(0.0, |d| d.as_secs_f64())
            }),
            nuevo_id: Arc::new(|| {
                let mut azar = [0_u8; 16];
                std::fs::File::open("/dev/urandom")?.read_exact(&mut azar)?;
                Ok(base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(azar))
            }),
        }
    }
}

/// Las variables del proceso que lee el servidor.
pub(super) type Entorno<'a> = &'a dyn Fn(&str) -> Option<String>;

/// `VARIABLE_CLAVE_PUBLICA`.
const VARIABLE_CLAVE_PUBLICA: &str = "BRIDA_CLAVE_PUBLICA_APP";
/// `DIRECTORIO_ESTADO`, bajo el HOME.
const DIRECTORIO_ESTADO: &str = ".local/state/modelos-motores";
/// `NOMBRE_AUDITORIA`.
const NOMBRE_AUDITORIA: &str = "asistente-auditoria.jsonl";
/// `NOMBRE_VISTA`: la sección y la pestaña que muestra la app.
const NOMBRE_VISTA: &str = "vista.json";

/// `Path.home()`: `$HOME` si está definido (aunque esté vacío), si no el de la cuenta.
fn carpeta_home(entorno: Entorno<'_>) -> PathBuf {
    entorno("HOME")
        .map(PathBuf::from)
        .or_else(std::env::home_dir)
        .unwrap_or_default()
}

/// `BRIDA_ASISTENTE_DIR` (solo pruebas), si no está vacío.
fn asistente_dir(entorno: Entorno<'_>) -> Option<PathBuf> {
    entorno("BRIDA_ASISTENTE_DIR")
        .filter(|d| !d.is_empty())
        .map(PathBuf::from)
}

/// `directorio_datos(entorno)`: donde viven las confirmaciones.
fn directorio_datos(entorno: Entorno<'_>) -> PathBuf {
    asistente_dir(entorno).unwrap_or_else(|| {
        carpeta_home(entorno)
            .join(DIRECTORIO_ESTADO)
            .join("asistente")
    })
}

/// `ruta_auditoria(entorno)`: `~/.local/state/modelos-motores/asistente-auditoria.jsonl`.
fn ruta_auditoria(entorno: Entorno<'_>) -> PathBuf {
    asistente_dir(entorno).map_or_else(
        || {
            carpeta_home(entorno)
                .join(DIRECTORIO_ESTADO)
                .join(NOMBRE_AUDITORIA)
        },
        |d| d.join(NOMBRE_AUDITORIA),
    )
}

/// `clave_publica_efectiva(entorno, por_defecto)`: la variable manda si tiene valor; mal formada
/// (no son 32 bytes en hexadecimal), ninguna decisión se acepta. Sin variable, la clave fijada al
/// empaquetar, que hoy no hay.
fn clave_publica_efectiva(entorno: Entorno<'_>) -> Option<Vec<u8>> {
    let bruto = entorno(VARIABLE_CLAVE_PUBLICA).filter(|v| !v.is_empty())?;
    desde_hex(bruto.trim_matches(crate::py::espacio)).filter(|clave| clave.len() == 32)
}

/// `bytes.fromhex(texto)`: pares de cifras hexadecimales (de cualquier caja), con espacios ASCII
/// solo entre pares. `None` con cualquier otra cosa, como el `ValueError` del original.
pub(super) fn desde_hex(texto: &str) -> Option<Vec<u8>> {
    let mut bytes = texto.bytes().peekable();
    let mut salida = Vec::with_capacity(texto.len() / 2);
    loop {
        while bytes.next_if(|b| b" \t\n\r\x0b\x0c".contains(b)).is_some() {}
        let Some(alto) = bytes.next() else {
            return Some(salida);
        };
        let cifra = |b: u8| char::from(b).to_digit(16).filter(|_| b.is_ascii());
        let alto = cifra(alto)?;
        let bajo = cifra(bytes.next()?)?;
        salida.push(u8::try_from(alto * 16 + bajo).ok()?);
    }
}

/// Un entero de JSON (no un booleano ni un flotante), como `isinstance(v, int)`.
pub(super) fn entero_json(valor: &Value) -> Option<i128> {
    valor
        .as_i64()
        .map(i128::from)
        .or_else(|| valor.as_u64().map(i128::from))
}

/// `PRIVADAS`: principios de los nombres de las herramientas que manejan datos de la persona.
const PRIVADAS: [&str; 4] = ["ui_", "mac_", "modelo_ejec", "personal_"];

/// `herramienta_privada(nombre)`: las de `PRIVADAS` no dejan sus argumentos ni su texto en
/// la auditoría. `Err` si el nombre es verdadero y no es texto (el `AttributeError` del original).
fn herramienta_privada(nombre: &Value) -> Result<bool, Fallo> {
    match nombre {
        Value::String(texto) => Ok(PRIVADAS
            .iter()
            .any(|principio| texto.starts_with(principio))),
        otro if !verdadero(Some(otro)) => Ok(false),
        _ => Err(Fallo::Interno(
            "AttributeError: el nombre de la herramienta no es texto".to_owned(),
        )),
    }
}

/// `DECISIONES`: el verbo de la orden y lo que firma la app.
fn decision_de(orden: &str) -> Option<&'static str> {
    match orden {
        "aprobar" => Some("aprobada"),
        "cancelar" => Some("cancelada"),
        _ => None,
    }
}

/// Escribe una línea en stderr; si está cerrado, no hay más que hacer.
fn avisar(linea: &str) {
    let _ = writeln!(io::stderr(), "{linea}");
}

/// `leer_firmas(texto)`: la firma de la decisión en hexadecimal y, en otra línea, la de la acción del
/// backend en JSON.
fn leer_firmas(texto: &str) -> Option<(Vec<u8>, Option<Value>)> {
    let texto = texto.trim_matches(crate::py::espacio);
    let (decision, accion) = texto.split_once('\n').unwrap_or((texto, ""));
    let firma_accion = if accion.trim_matches(crate::py::espacio).is_empty() {
        None
    } else {
        Some(json_py::cargar(accion).ok()??).filter(|firma| !firma.is_null())
    };
    if firma_accion
        .as_ref()
        .is_some_and(|firma| !firma_accion_valida(firma))
    {
        return None;
    }
    let decision = desde_hex(decision.trim_matches(crate::py::espacio))?;
    Some((decision, firma_accion))
}

/// `decidir(entorno, argumentos, clave_publica, firma_texto)`: `confirmar <id> aprobar|cancelar`.
fn decidir(
    entorno: Entorno<'_>,
    argumentos: &[String],
    clave: Option<Vec<u8>>,
    firma_texto: &str,
    deps: &Deps,
) -> u8 {
    let [cid, orden] = argumentos else {
        avisar("uso: brida brida-mcp confirmar <id> aprobar|cancelar (firma por stdin)");
        return 2;
    };
    let Some(decision) = decision_de(orden) else {
        avisar("uso: brida brida-mcp confirmar <id> aprobar|cancelar (firma por stdin)");
        return 2;
    };
    if clave.is_none() {
        avisar("sin clave pública de la app: ninguna decisión se acepta");
        return 1;
    }
    let directorio = directorio_datos(entorno);
    let confirmaciones = Confirmaciones::new(
        directorio.join("confirmaciones"),
        clave,
        Arc::clone(&deps.ahora),
        Arc::clone(&deps.nuevo_id),
    );
    let auditoria = Auditoria::new(ruta_auditoria(entorno), Arc::clone(&deps.ahora));
    match decidir_con(&confirmaciones, &auditoria, cid, decision, firma_texto) {
        Ok(codigo) => codigo,
        Err(Fallo::Interno(motivo) | Fallo::Limite(motivo)) => {
            avisar(&format!("fallo interno: {motivo}"));
            1
        }
        Err(Fallo::Firma | Fallo::Caducada) => 1,
    }
}

fn decidir_con(
    confirmaciones: &Confirmaciones,
    auditoria: &Auditoria,
    cid: &str,
    decision: &'static str,
    firma_texto: &str,
) -> Result<u8, Fallo> {
    let Some(pendiente) = confirmaciones.pendiente(cid)? else {
        avisar("no hay ninguna acción pendiente con ese identificador");
        return Ok(1);
    };
    let campo = |clave: &str| pendiente.get(clave).cloned().unwrap_or(Value::Null);
    let resultado =
        leer_firmas(firma_texto)
            .ok_or(Fallo::Firma)
            .and_then(|(firma, firma_accion)| {
                if decision == "aprobada" {
                    confirmaciones.aprobar(cid, &firma, firma_accion.as_ref())
                } else {
                    confirmaciones.cancelar(cid, &firma).map(drop)
                }
            });
    match resultado {
        Ok(()) => {}
        Err(Fallo::Firma) => {
            auditoria.registrar(Evento {
                herramienta: campo("herramienta"),
                nivel: campo("nivel"),
                argumentos: Value::Object(Map::new()),
                estado: "denegada",
                causa: Some(Causa::Veto),
                detalle: Some(Value::from("decisión sin firma válida de la app")),
                confirmacion_id: Some(cid.to_owned()),
                ..Evento::default()
            })?;
            avisar("firma no válida");
            return Ok(1);
        }
        Err(Fallo::Caducada) => {
            avisar("la acción pendiente caducó");
            return Ok(1);
        }
        Err(otro) => return Err(otro),
    }
    let nombre = campo("herramienta");
    // Misma regla que al auditar en el servidor: la decisión no deja en la auditoría lo que
    // escribió la persona. Los argumentos del pendiente ya vienen sin sus textos libres.
    let de_interfaz = herramienta_privada(&nombre)?;
    let privada = de_interfaz || campo("privada") == true;
    auditoria.registrar(Evento {
        herramienta: nombre,
        nivel: campo("nivel"),
        argumentos: if de_interfaz {
            Value::Object(Map::new())
        } else {
            campo("argumentos")
        },
        estado: decision,
        detalle: (!privada).then(|| campo("impacto")),
        confirmado_por: Some(ORIGEN_APP),
        confirmacion_id: Some(cid.to_owned()),
        ..Evento::default()
    })?;
    let _ = writeln!(io::stdout(), "{decision}");
    Ok(0)
}

/// `confirmar <id> aprobar|cancelar` con la firma por la entrada estándar, que se lee entera
/// antes de mirar los argumentos (como el original). Una entrada que no es UTF-8 acaba con 1.
pub(super) fn confirmar(argumentos: &[String], entorno: Entorno<'_>, deps: &Deps) -> u8 {
    let mut entrada = Vec::new();
    if io::stdin().read_to_end(&mut entrada).is_err() {
        avisar("no se pudo leer la firma de la entrada estándar");
        return 1;
    }
    let Ok(firma_texto) = String::from_utf8(entrada) else {
        avisar("la firma de la entrada estándar no es UTF-8");
        return 1;
    };
    decidir(
        entorno,
        argumentos,
        clave_publica_efectiva(entorno),
        &firma_texto,
        deps,
    )
}

/// Los bytes en hexadecimal en minúsculas (`bytes.hex()`).
fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut s, b| {
            use std::fmt::Write as _;
            let _ = write!(s, "{b:02x}");
            s
        })
}

/// `shutil.which(nombre)`: el primer ejecutable con ese nombre en el `PATH` del proceso.
fn en_path(nombre: &str) -> Option<String> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|carpeta| carpeta.join(nombre))
        .find(|ruta| brida_nucleo::util::es_ejecutable(ruta))
        .map(|ruta| ruta.to_string_lossy().into_owned())
}

/// `idioma_activo(entorno)`: el idioma en que la app muestra la aprobación, con la misma prioridad
/// que usa el backend.
fn idioma_activo(entorno: Entorno<'_>) -> &'static str {
    ["BRIDA_IDIOMA_ORDEN", "LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .find_map(|clave| codigo_locale(&entorno(clave)?))
        .unwrap_or("es")
}

/// `construir_invocador(entorno, clave_publica)` y `bucle`: el servidor MCP por stdio.
fn servir(entorno: Entorno<'_>, deps: &Deps) -> u8 {
    let directorio = directorio_datos(entorno);
    let binario_mc = entorno("BRIDA_MODELOS_CONTROL")
        .filter(|b| !b.is_empty())
        .or_else(|| en_path("modelos-control"))
        .unwrap_or_else(|| "modelos-control".to_owned());
    let binario_abrir = entorno("BRIDA_ABRIR").unwrap_or_else(|| "/usr/bin/open".to_owned());
    let abrir: Abrir = Rc::new(move |url: &str| abrir_enlace(&binario_abrir, url));
    let marcas = Rc::new(Marcas::new(entorno(VARIABLE_MARCAS)));
    let procedencia = Procedencia::new(&directorio);
    let al_leer = {
        let (marcas, procedencia) = (Rc::clone(&marcas), procedencia.clone());
        move |crudo: &Value| {
            if procedencia.reconoce(crudo) {
                marcas.poner(Marca::DeFuera);
            }
        }
    };
    let modelos_control = Rc::new(ModelosControl::new(binario_mc).al_leer(al_leer));
    let catalogo = modelos_control
        .catalogo_operaciones()
        .map_err(|fallo| fallo.to_string());
    let construido = catalogo.and_then(|catalogo| {
        let suyas: Vec<(String, String)> = validar_catalogo(&catalogo)?
            .iter()
            .map(|operacion| (texto_py(&operacion["id"]), texto_py(&operacion["area"])))
            .collect();
        // Las herramientas de la persona llegan por el entorno que la app da a este servidor.
        let permitidas = herramientas_permitidas(
            entorno(VARIABLE_HERRAMIENTAS_PERSONA).as_deref(),
            suyas.iter().map(|(nombre, _)| nombre.as_str()),
            &mut io::stderr(),
        );
        let areas = Rc::new(Areas::new(suyas, permitidas));
        let herramientas = construir_catalogo(
            &modelos_control,
            &catalogo,
            abrir,
            idioma_activo(entorno),
            &areas,
            directorio.join(NOMBRE_VISTA),
        )?;
        let listas = catalogo["referencias"].clone();
        let modelos_control = Rc::clone(&modelos_control);
        let leer = move |id: &str| modelos_control.filas(&catalogo, id);
        Ok((
            herramientas,
            areas,
            Referencias::new(listas, Box::new(leer)),
        ))
    });
    let (herramientas, areas, referencias) = match construido {
        Ok(construido) => construido,
        Err(fallo) => {
            avisar(&fallo);
            return 1;
        }
    };
    let invocador = Invocador::new(
        herramientas,
        Confirmaciones::new(
            directorio.join("confirmaciones"),
            clave_publica_efectiva(entorno),
            Arc::clone(&deps.ahora),
            Arc::clone(&deps.nuevo_id),
        )
        .de_sesion(entorno(VARIABLE_SESION).unwrap_or_default()),
        Auditoria::new(ruta_auditoria(entorno), Arc::clone(&deps.ahora)),
        areas,
        marcas,
        Some(procedencia),
        referencias,
    );
    let servidor = Servidor::new(invocador, idioma_activo(entorno));
    match bucle(
        &servidor,
        &mut io::stdin().lock(),
        &mut io::stdout().lock(),
        &mut io::stderr(),
    ) {
        Ok(()) => 0,
        Err(fallo) => {
            avisar(&format!("brida-mcp: {fallo}"));
            1
        }
    }
}

/// `main(argumentos)`: `serve` (por defecto) o `confirmar <id> aprobar|cancelar`.
fn principal(argumentos: &[String], entorno: Entorno<'_>, deps: &Deps) -> u8 {
    match argumentos {
        [orden, resto @ ..] if orden == "confirmar" => confirmar(resto, entorno, deps),
        [] => servir(entorno, deps),
        [orden] if orden == "serve" => servir(entorno, deps),
        _ => {
            avisar("uso: brida brida-mcp [serve | confirmar <id> aprobar|cancelar]");
            2
        }
    }
}

/// La orden `brida-mcp`.
pub(crate) fn ejecutar(argumentos: &[String]) -> ExitCode {
    let entorno = |clave: &str| std::env::var(clave).ok();
    ExitCode::from(principal(argumentos, &entorno, &Deps::reales()))
}

/// `brida-mcp …` con el reloj fijo y los ids `prueba-id-<base+1>`, `prueba-id-<base+2>`… (siete
/// cifras), para `brida-prueba`: `<ahora> <base> [serve | confirmar <id> aprobar|cancelar]`.
pub(crate) fn de_prueba(argumentos: &[String]) -> u8 {
    let uso = "uso: brida-mcp-json <ahora> <base> [serve | confirmar <id> aprobar|cancelar]";
    let (Some(ahora), Some(base)) = (
        argumentos.first().and_then(|a| a.parse::<f64>().ok()),
        argumentos.get(1).and_then(|a| a.parse::<u32>().ok()),
    ) else {
        avisar(uso);
        return 2;
    };
    let contador = Arc::new(std::sync::atomic::AtomicU32::new(base));
    let deps = Deps {
        ahora: Arc::new(move || ahora),
        nuevo_id: Arc::new(move || {
            let n = contador.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
            Ok(format!("prueba-id-{n:07}"))
        }),
    };
    let entorno = |clave: &str| std::env::var(clave).ok();
    principal(&argumentos[2..], &entorno, &deps)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn hexadecimal_como_bytes_fromhex() {
        assert_eq!(desde_hex("0aFF"), Some(vec![0x0a, 0xff]));
        assert_eq!(desde_hex(" 0a \t\n ff\x0c"), Some(vec![0x0a, 0xff]));
        assert_eq!(desde_hex(""), Some(vec![]));
        assert_eq!(desde_hex("0 a"), None);
        assert_eq!(desde_hex("0a0"), None);
        assert_eq!(desde_hex("0g"), None);
        assert_eq!(desde_hex("0a\u{a0}ff"), None);
        assert_eq!(desde_hex("0a\x1cff"), None);
    }

    #[test]
    fn la_firma_de_la_accion_va_en_otra_linea() {
        let accion =
            serde_json::json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": "v"});
        assert_eq!(leer_firmas(" 0a\n"), Some((vec![0x0a], None)));
        assert_eq!(leer_firmas("0a\nnull"), Some((vec![0x0a], None)));
        assert_eq!(
            leer_firmas(&format!("0a \n{accion}\n")),
            Some((vec![0x0a], Some(accion)))
        );
        assert_eq!(leer_firmas("0a\n{\"valor\": \"v\"}"), None);
        assert_eq!(leer_firmas("0a\nroto"), None);
    }

    #[test]
    fn clave_publica_del_entorno() {
        let con = |valor: &'static str| {
            move |clave: &str| (clave == VARIABLE_CLAVE_PUBLICA).then(|| valor.to_owned())
        };
        let clave = "ab".repeat(32);
        assert_eq!(
            clave_publica_efectiva(&con(Box::leak(format!(" {clave}\n").into_boxed_str()))),
            Some(vec![0xab; 32])
        );
        assert_eq!(clave_publica_efectiva(&con("")), None);
        assert_eq!(clave_publica_efectiva(&con("abcd")), None);
        assert_eq!(clave_publica_efectiva(&con("zz")), None);
        assert_eq!(clave_publica_efectiva(&|_: &str| None), None);
    }

    #[test]
    fn el_idioma_de_la_app_manda_sobre_el_del_sistema() {
        let con = |app: Option<&'static str>| {
            move |clave: &str| match clave {
                "BRIDA_IDIOMA_ORDEN" => app.map(str::to_owned),
                "LANG" => Some("en_US.UTF-8".to_owned()),
                _ => None,
            }
        };
        assert_eq!(idioma_activo(&con(Some("zh-Hans"))), "zh-Hans");
        assert_eq!(idioma_activo(&con(Some("fr"))), "en");
        assert_eq!(idioma_activo(&con(None)), "en");
        assert_eq!(idioma_activo(&|_: &str| None), "es");
    }

    #[test]
    fn privadas_por_nombre() {
        for nombre in [
            "ui_filtrar",
            "mac_actuar",
            "modelo_ejecutar",
            "personal_ver",
        ] {
            assert!(matches!(
                herramienta_privada(&Value::from(nombre)),
                Ok(true)
            ));
        }
        assert!(matches!(
            herramienta_privada(&Value::from("estado")),
            Ok(false)
        ));
        assert!(matches!(herramienta_privada(&Value::Null), Ok(false)));
        assert!(matches!(herramienta_privada(&Value::from("")), Ok(false)));
        assert!(herramienta_privada(&Value::from(3)).is_err());
    }
}
