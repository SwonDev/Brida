//! La parte de `comparativa_motores.py` que usa `modelos-vigilante` en cada pasada: los avisos
//! pendientes de la comparativa, su confirmación, la vigilancia de los cambios de motor aplicados
//! (con su vuelta atrás) y la ruta de la cola de comparativas.
//!
//! Medir, puntuar, programar y aplicar siguen en Python: solo los usa la propia comparativa. Las
//! rutas se resuelven en cada llamada (el original las fija al importar). Los efectos se aplican en
//! orden, como en el original: si una entrada lanza, lo de las anteriores ya está hecho.

use std::fs;
use std::io::Write as _;
use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::json_py::{self, texto_py, verdadero};
use crate::motores::catalogo::orden_propia;
use crate::procesos::{Salida, con_espera};
use crate::servicios_externos::sonda::objeto_json;
use crate::{Cerrojo, RutasBrida, posix};

/// `CONTEXTO_MINIMO`: el contexto al que se vuelve si el cambio no anotó el anterior.
pub const CONTEXTO_MINIMO: i64 = 131_072;
/// El motivo con que el vigilante revierte un cambio.
const MOTIVO_CAIDO: &str = "el servicio no responde";
/// Tope del registro antes de rotarlo a `.1`.
const MAX_LOG: u64 = 2 * 1024 * 1024;
/// `sprint(..., timeout=900)`.
const ESPERA_ORDEN: Duration = Duration::from_mins(15);
/// La notificación de `avisar` espera como mucho 10 s.
const ESPERA_AVISO: Duration = Duration::from_secs(10);
/// `_get(..., 4)` del latido de salud.
const ESPERA_SALUD: Duration = Duration::from_secs(4);
/// Lo más que se lee del cuerpo del latido.
const MAX_SALUD: usize = 4 * 1024 * 1024;

/// La excepción con la que falla el original (`type(error).__name__`) y su causa.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ErrorComparativa {
    tipo: &'static str,
    mensaje: String,
}

impl ErrorComparativa {
    fn nuevo(tipo: &'static str, mensaje: impl Into<String>) -> Self {
        Self {
            tipo,
            mensaje: mensaje.into(),
        }
    }

    /// Nombre de la excepción del original: `AttributeError`, `TypeError`, `ValueError`,
    /// `UnicodeDecodeError` o una de `OSError` (`FileNotFoundError`, `PermissionError`…).
    pub const fn tipo(&self) -> &'static str {
        self.tipo
    }

    /// Causa legible.
    pub fn mensaje(&self) -> &str {
        &self.mensaje
    }
}

impl std::fmt::Display for ErrorComparativa {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.tipo, self.mensaje)
    }
}

impl std::error::Error for ErrorComparativa {}

/// La subclase de `OSError` de un error de E/S.
fn de_io(error: &std::io::Error) -> ErrorComparativa {
    use std::io::ErrorKind as K;
    let tipo = match error.kind() {
        K::NotFound => "FileNotFoundError",
        K::PermissionDenied => "PermissionError",
        K::AlreadyExists => "FileExistsError",
        K::NotADirectory => "NotADirectoryError",
        K::IsADirectory => "IsADirectoryError",
        _ => "OSError",
    };
    ErrorComparativa::nuevo(tipo, error.to_string())
}

/// Ejecuta una orden (`argv` completo) y devuelve su salida, o el nombre de la excepción con que
/// `subprocess.run` no llegó a darla (`FileNotFoundError`, `TimeoutExpired`…).
pub type FnOrden = Arc<dyn Fn(&[String]) -> Result<Salida, &'static str> + Send + Sync>;
/// Muestra una notificación del sistema con ese texto; sus fallos no cuentan.
pub type FnNotificar = Arc<dyn Fn(&str) + Send + Sync>;
/// ¿Responde esa URL de salud con un objeto JSON?
pub type FnSalud = Arc<dyn Fn(&str) -> bool + Send + Sync>;
/// `time.time()`.
pub type FnReloj = Arc<dyn Fn() -> f64 + Send + Sync>;
/// Escribe una línea del registro por la salida estándar (el `print` de `log`).
pub type FnImprimir = Arc<dyn Fn(&str) + Send + Sync>;

/// Lo que la comparativa toca fuera del estado: órdenes, notificaciones, red local y reloj.
#[derive(Clone)]
pub struct Deps {
    /// `sprint`: las órdenes de `modelos-control` de la vuelta atrás.
    pub orden: FnOrden,
    /// La notificación de `avisar` (`osascript`).
    pub notificar: FnNotificar,
    /// `_salud`: el latido `/health` del servicio compartido.
    pub salud: FnSalud,
    /// `time.time()`; la hora local de los registros sale de él.
    pub ahora: FnReloj,
    /// El `print` de cada línea del registro.
    pub imprimir: FnImprimir,
}

impl std::fmt::Debug for Deps {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Deps").finish_non_exhaustive()
    }
}

impl Deps {
    /// Las dependencias del original: procesos de verdad con sus plazos, `osascript` con el texto
    /// por `argv`, el latido solo a loopback y el reloj del sistema.
    pub fn reales() -> Self {
        Self {
            orden: Arc::new(|argv: &[String]| {
                let (programa, resto) = argv.split_first().ok_or("IndexError")?;
                con_espera(Command::new(programa).args(resto), ESPERA_ORDEN).map_err(|e| match e {
                    crate::Error::Io { causa, .. } => match causa.kind() {
                        std::io::ErrorKind::TimedOut => "TimeoutExpired",
                        std::io::ErrorKind::NotFound => "FileNotFoundError",
                        std::io::ErrorKind::PermissionDenied => "PermissionError",
                        _ => "OSError",
                    },
                    _ => "OSError",
                })
            }),
            notificar: Arc::new(|texto: &str| {
                // El texto va por `argv`, nunca dentro del guion.
                let _ = con_espera(
                    Command::new("osascript").args([
                        "-e",
                        "on run argv",
                        "-e",
                        "display notification (item 1 of argv) with title (item 2 of argv)",
                        "-e",
                        "end run",
                        texto,
                        "Motores locales / comparativa",
                    ]),
                    ESPERA_AVISO,
                );
            }),
            salud: Arc::new(|url: &str| objeto_json(url, ESPERA_SALUD, MAX_SALUD).is_some()),
            ahora: Arc::new(|| {
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map_or(0.0, |d| d.as_secs_f64())
            }),
            imprimir: Arc::new(|linea: &str| {
                let mut salida = std::io::stdout().lock();
                let _ = writeln!(salida, "{linea}");
                let _ = salida.flush();
            }),
        }
    }
}

/// `COLA`: `comparativas.json`, la cola de comparativas programadas.
pub fn cola(rutas: &RutasBrida) -> String {
    en_estado(rutas, "comparativas.json")
}

fn en_estado(rutas: &RutasBrida, nombre: &str) -> String {
    posix::unir(rutas.raiz_estado(), &[nombre])
}

fn avisos(rutas: &RutasBrida) -> String {
    en_estado(rutas, "comparativa-avisos.json")
}

fn cambios(rutas: &RutasBrida) -> String {
    en_estado(rutas, "cambios-motor.json")
}

/// `avisos_pendientes()`: los avisos que aún no ha recogido el vigilante, por clave.
///
/// # Errors
///
/// `AttributeError` si el archivo no es un objeto: el `.items()` con que el vigilante los recorre.
pub fn avisos_pendientes(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorComparativa> {
    match leer(&avisos(rutas)).unwrap_or_else(|| json!({})) {
        Value::Object(pendientes) => Ok(pendientes),
        otro => Err(sin_metodo(&otro, "items")),
    }
}

/// `confirmar_aviso(clave)`: quita el aviso ya recogido.
///
/// # Errors
///
/// La excepción del original con un archivo que no es un objeto (`TypeError`, `AttributeError`)
/// o el `OSError` al guardarlo.
pub fn confirmar_aviso(rutas: &RutasBrida, clave: &str) -> Result<(), ErrorComparativa> {
    let ruta = avisos(rutas);
    let mut pendientes = leer(&ruta).unwrap_or_else(|| json!({}));
    if !contiene(&pendientes, clave)? {
        return Ok(());
    }
    match &mut pendientes {
        Value::Object(mapa) => {
            mapa.shift_remove(clave);
        }
        Value::Array(_) => return Err(ErrorComparativa::nuevo("TypeError", "list.pop")),
        otro => return Err(sin_metodo(otro, "pop")),
    }
    guardar(&ruta, &pendientes)
}

/// `vigilar_cambios()`: cada cambio de motor activo se comprueba con el latido de su servicio. Si
/// no responde, se vuelve atrás en el acto; si responde hasta el final de su ventana (`hasta`), se
/// confirma. Devuelve una entrada por cambio, en el orden del archivo.
///
/// Bloquea: cada vuelta atrás lanza dos órdenes de hasta 900 s y una notificación de hasta 10 s.
///
/// # Errors
///
/// La excepción con que lanza el original (archivos que no tienen la forma que recorre, valores que
/// `int()` o `float()` no convierten, salida de una orden que no es UTF-8 o el `OSError` al
/// guardar). Lo hecho con las entradas anteriores queda hecho.
pub fn vigilar_cambios(
    rutas: &RutasBrida,
    deps: &Deps,
) -> Result<Vec<Map<String, Value>>, ErrorComparativa> {
    let ahora = (deps.ahora)();
    let mut salida = Vec::new();
    for (ident, cambio) in cambios_activos(rutas)? {
        if !salud(rutas, deps, &ident)? {
            let anterior = no_vacio(cambio.get("anterior"));
            let reversion = revertir(rutas, deps, &ident, &anterior)?;
            let sin_cambio = verdadero(reversion.get("sin_cambio"));
            let confirmada = sin_cambio || verdadero(reversion.get("ok"));
            let mut entrada = Map::new();
            entrada.insert("modelo".to_owned(), Value::from(ident.as_str()));
            entrada.extend(reversion);
            salida.push(entrada);
            let motor_anterior = obtener(&anterior, "motor")?;
            let motor_actual = texto_py(cambio.get("motor").unwrap_or(&Value::Null));
            let motor_anterior = texto_py(&motor_anterior);
            let detalle = if sin_cambio {
                format!("la vuelta a {motor_anterior} ya estaba aplicada")
            } else if confirmada {
                format!("vuelto a {motor_anterior}")
            } else {
                format!("no se pudo confirmar la vuelta a {motor_anterior}")
            };
            let texto = format!("{ident}: el motor {motor_actual} no responde; {detalle}");
            avisar(
                rutas,
                deps,
                &format!("inestable:{ident}:{}", trunc(ahora)),
                &texto,
            )?;
            continue;
        }
        let estado = match cambio.get("hasta") {
            Some(hasta) if verdadero(Some(hasta)) => {
                let limite = flotante_py(hasta)?;
                if limite != 0.0 && ahora >= limite {
                    confirmar_cambio(rutas, deps, &ident)?;
                    "confirmado"
                } else {
                    "sano"
                }
            }
            _ => "sano",
        };
        let mut entrada = Map::new();
        entrada.insert("modelo".to_owned(), Value::from(ident.as_str()));
        entrada.insert("estado".to_owned(), Value::from(estado));
        salida.push(entrada);
    }
    Ok(salida)
}

/// `cambio_activo()` sin modelo: los cambios en estado `activo`, por modelo.
fn cambios_activos(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorComparativa> {
    let datos = no_vacio(leer(&cambios(rutas)).as_ref());
    let Value::Object(datos) = datos else {
        return Err(sin_metodo(&datos, "items"));
    };
    let mut activos = Map::new();
    for (ident, cambio) in datos {
        if obtener(&cambio, "estado")?.as_str() == Some("activo") {
            activos.insert(ident, cambio);
        }
    }
    Ok(activos)
}

/// `_salud(ident)`: el puerto del servicio compartido del catálogo y su latido.
fn salud(rutas: &RutasBrida, deps: &Deps, ident: &str) -> Result<bool, ErrorComparativa> {
    let mut catalogo = catalogo(rutas)?;
    crate::puertos::poner_vigentes(rutas, &mut catalogo);
    let spec = catalogo.get(ident).cloned().unwrap_or_else(|| json!({}));
    let compartido = no_vacio(spec.get("compartido"));
    let puerto = obtener(&compartido, "puerto")?;
    // Un puerto falso (`if not puerto`) tampoco es un número de puerto.
    Ok(numero_de_puerto(&puerto)
        .is_some_and(|n| (deps.salud)(&format!("http://127.0.0.1:{n}/health"))))
}

/// El puerto con que el original llega a conectar: un entero de 1 a 65535, como número o como
/// cifras. Otra cosa no conecta (`InvalidURL`, `OverflowError` o un anfitrión que no existe); los
/// textos raros que `http.client` aún admitiría (espacios, signo, `_`, una ruta detrás) no se
/// siguen: el latido se da por caído.
fn numero_de_puerto(puerto: &Value) -> Option<u16> {
    let numero = match puerto {
        Value::Number(n) => n.as_u64()?,
        Value::String(s) if !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit()) => {
            s.parse().ok()?
        }
        _ => return None,
    };
    u16::try_from(numero).ok().filter(|n| *n > 0)
}

/// `catalogo()`: los modelos del catálogo (`modelos` o la raíz) que son objetos y no ambiguos.
fn catalogo(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorComparativa> {
    let datos = no_vacio(leer(rutas.catalogo()).as_ref());
    let modelos = match &datos {
        Value::Object(raiz) => raiz.get("modelos").unwrap_or(&datos).clone(),
        otro => return Err(sin_metodo(otro, "get")),
    };
    let Value::Object(modelos) = modelos else {
        return Err(sin_metodo(&modelos, "items"));
    };
    Ok(modelos
        .into_iter()
        .filter(|(_, v)| v.as_object().is_some_and(|o| !verdadero(o.get("ambiguo"))))
        .collect())
}

/// El motor y el contexto efectivos de `fallback_hardware._spec_vigente`. Si la lectura o la
/// conversión no permite comprobarlo, no se presupone que la vuelta ya esté aplicada: el CAS sigue
/// siendo la última protección frente a un pin del usuario.
fn motor_contexto_vigente(rutas: &RutasBrida, ident: &str) -> Option<(String, Entero)> {
    let datos = no_vacio(leer(rutas.catalogo()).as_ref());
    let modelos = datos.as_object()?.get("modelos").unwrap_or(&datos);
    let mut spec = modelos.as_object()?.get(ident)?.as_object()?.clone();
    let overrides = no_vacio(leer(rutas.overrides()).as_ref());
    if let Some(cambios) = overrides
        .as_object()
        .and_then(|mapa| mapa.get(ident))
        .and_then(Value::as_object)
    {
        for clave in ["motor_elegido", "motor", "contexto", "contexto_max"] {
            if let Some(valor) = cambios.get(clave) {
                spec.insert(clave.to_owned(), valor.clone());
            }
        }
    }
    let motor = spec
        .get("motor_elegido")
        .filter(|valor| verdadero(Some(valor)))
        .or_else(|| spec.get("motor").filter(|valor| verdadero(Some(valor))))
        .map_or_default(texto_py);
    let contexto = spec
        .get("contexto")
        .filter(|valor| verdadero(Some(valor)))
        .cloned()
        .unwrap_or_else(|| Value::from(0));
    Some((motor, entero_py(&contexto).ok()?))
}

fn error_de_nucleo(error: &crate::Error) -> ErrorComparativa {
    match error {
        crate::Error::Io { causa, .. } => de_io(causa),
        _ => ErrorComparativa::nuevo("OSError", error.to_string()),
    }
}

fn error_de_cerrojo(error: &crate::Error) -> ErrorComparativa {
    ErrorComparativa::nuevo("ErrorAperturaCerrojo", error.to_string())
}

/// Registra la vuelta automática con el mismo cerrojo y el mismo archivo que el vigilante Python.
/// Los campos de errores y degradaciones se conservan para que un revertido no reinicie los topes.
fn registrar_par_vigilante(
    rutas: &RutasBrida,
    ident: &str,
    motor: &str,
) -> Result<(), ErrorComparativa> {
    let ident = ident.trim();
    let motor = motor.trim();
    if ident.is_empty() || motor.is_empty() {
        return Err(ErrorComparativa::nuevo(
            "ValueError",
            "el modelo y el motor deben estar identificados",
        ));
    }
    let ruta = rutas.estado("fallback-hardware.json");
    let cerrojo = format!("{ruta}.lock");
    let _guardia = Cerrojo::tomar(Path::new(&cerrojo)).map_err(|error| error_de_cerrojo(&error))?;
    let mut estado = match fs::read(&ruta) {
        Ok(bytes) => serde_json::from_slice::<Value>(&bytes).map_err(|_| {
            ErrorComparativa::nuevo("_EstadoInvalido", "el estado guardado no es JSON válido")
        })?,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => estado_vacio(),
        Err(error) => return Err(de_io(&error)),
    };
    let Value::Object(mapa) = &mut estado else {
        return Err(ErrorComparativa::nuevo(
            "_EstadoInvalido",
            "la raíz del estado no es un objeto",
        ));
    };
    let Some(Value::Object(degradaciones)) = mapa.get("degradaciones") else {
        return Err(ErrorComparativa::nuevo(
            "_EstadoInvalido",
            "las degradaciones no son un objeto",
        ));
    };
    if degradaciones
        .iter()
        .any(|(clave, entrada)| !entrada_degradacion_valida(clave, entrada))
    {
        return Err(ErrorComparativa::nuevo(
            "_EstadoInvalido",
            "hay una degradación malformada",
        ));
    }
    for clave in ["fallidos", "degradaciones_log", "errores", "vigilante"] {
        if !mapa.get(clave).is_some_and(Value::is_object) {
            mapa.insert(clave.to_owned(), json!({}));
        }
    }
    mapa.insert("version_contrato".to_owned(), Value::from(1));
    let Some(Value::Object(vigilante)) = mapa.get_mut("vigilante") else {
        return Err(ErrorComparativa::nuevo(
            "_EstadoInvalido",
            "el vigilante no es un objeto",
        ));
    };
    let mut entrada = match vigilante.get(ident) {
        Some(Value::Object(entrada)) => entrada.clone(),
        _ => Map::new(),
    };
    entrada.insert("par".to_owned(), json!({"motor": motor, "origen": "auto"}));
    entrada.insert("cupo".to_owned(), Value::from(1));
    entrada.insert("reinicios".to_owned(), json!([]));
    vigilante.insert(ident.to_owned(), Value::Object(entrada));
    let mut serializado = json_py::volcar_con_sangria(&estado, 1);
    serializado.push('\n');
    crate::escribir_privado(Path::new(&ruta), serializado.as_bytes())
        .map_err(|error| error_de_nucleo(&error))
}

fn estado_vacio() -> Value {
    let mut estado = Map::new();
    estado.insert("version_contrato".to_owned(), Value::from(1));
    estado.insert("degradaciones".to_owned(), json!({}));
    estado.insert("fallidos".to_owned(), json!({}));
    estado.insert("degradaciones_log".to_owned(), json!({}));
    estado.insert("errores".to_owned(), json!({}));
    estado.insert("vigilante".to_owned(), json!({}));
    Value::Object(estado)
}

fn entrada_degradacion_valida(clave: &str, entrada: &Value) -> bool {
    let Some(entrada) = entrada.as_object() else {
        return false;
    };
    let estados = [
        "en_curso",
        "degradado",
        "sin_alternativa",
        "revertido",
        "reversion_incompleta",
        "pin-usuario",
    ];
    let motivos = [
        "motor_no_cabe",
        "motor_no_responde",
        "motor_no_arranca",
        "vigilante_reinicios",
        "manual",
    ];
    let errores = [
        "ident_invalido",
        "motivo_desconocido",
        "sin_modelo",
        "sin_anterior",
        "perfil_incompleto",
        "plazo",
        "ya_en_curso",
        "aplicar",
        "aplicar_excepcion",
        "hijo_sin_resultado",
        "estado_invalido",
        "reserva",
    ];
    let numero_finito = |valor: &Value| valor.as_f64().is_some_and(f64::is_finite);
    let estado = entrada.get("estado").and_then(Value::as_str);
    let fecha = entrada.get("fecha");
    let motivo = entrada.get("codigo_motivo").and_then(Value::as_str);
    let anterior = entrada.get("anterior").is_some_and(Value::is_object);
    if clave.is_empty()
        || !estado.is_some_and(|valor| estados.contains(&valor))
        || !fecha.is_some_and(numero_finito)
        || !motivo.is_some_and(|valor| motivos.contains(&valor))
        || !anterior
    {
        return false;
    }
    if entrada
        .get("medicion")
        .is_some_and(|v| !v.is_null() && !numero_finito(v))
        || entrada.get("codigo_error").is_some_and(|v| {
            !v.is_null() && !v.as_str().is_some_and(|valor| errores.contains(&valor))
        })
        || entrada
            .get("veredicto")
            .is_some_and(|v| !v.is_null() && !v.is_string())
        || entrada
            .get("motor")
            .is_some_and(|v| !v.is_null() && !v.is_string())
        || entrada
            .get("contexto")
            .is_some_and(|v| !v.is_null() && v.as_i64().is_none() && v.as_u64().is_none())
        || entrada
            .get("memoria_gib")
            .is_some_and(|v| !v.is_null() && v.as_f64().is_none())
        || entrada
            .get("intentado")
            .is_some_and(|v| !v.is_null() && !v.is_object())
        || entrada
            .get("idempotencia_guardada")
            .is_some_and(|v| !v.is_null() && !v.is_boolean())
    {
        return false;
    }
    true
}

fn valor_entero(valor: Entero) -> Value {
    match valor {
        Entero::Exacto(numero) => i64::try_from(numero)
            .map(Value::from)
            .or_else(|_| u64::try_from(numero).map(Value::from))
            // guardar_cambios sustituye este marcador por el entero decimal exacto antes de escribir.
            .unwrap_or(Value::Null),
        Entero::Grande(numero) => Value::from(numero),
    }
}

fn contexto_entero_crudo(contenido: &str, ident: &str) -> Option<String> {
    let clave = format!("{}: {{", json_py::volcar(&Value::from(ident)));
    let inicio_registro = contenido.find(&clave)? + clave.len();
    let inicio_contexto = inicio_registro + contenido[inicio_registro..].find("\"contexto\": ")?;
    let inicio_valor = inicio_contexto + "\"contexto\": ".len();
    let fin = contenido[inicio_valor..].find([',', '\n', '}'])?;
    let valor = contenido[inicio_valor..inicio_valor + fin].trim();
    let cifras = valor.strip_prefix('-').unwrap_or(valor);
    if cifras.is_empty() || !cifras.bytes().all(|caracter| caracter.is_ascii_digit()) {
        return None;
    }
    let cabe_en_json_number = valor.parse::<i64>().is_ok() || valor.parse::<u64>().is_ok();
    (!cabe_en_json_number).then(|| valor.to_owned())
}

fn reemplazar_contexto(serializado: &mut String, ident: &str, valor: &str) {
    let clave = format!("{}: {{", json_py::volcar(&Value::from(ident)));
    let Some(inicio_registro) = serializado.find(&clave) else {
        return;
    };
    let inicio_contexto = inicio_registro + clave.len();
    let Some(campo) = serializado[inicio_contexto..].find("\"contexto\": ") else {
        return;
    };
    let inicio_valor = inicio_contexto + campo + "\"contexto\": ".len();
    if let Some(fin) = serializado[inicio_valor..].find([',', '\n', '}']) {
        serializado.replace_range(inicio_valor..inicio_valor + fin, valor);
    }
}

/// `serde_json::Number` solo conserva enteros hasta `u64`; al actualizar CAMBIOS, la conversión
/// Python de un float como `1e40` debe quedar como el entero decimal exacto que produjo `int()`.
fn guardar_cambios(
    ruta: &str,
    datos: &Value,
    reemplazo: Option<(&str, Entero)>,
) -> Result<(), ErrorComparativa> {
    let mut serializado = json_py::volcar_con_sangria(datos, 1);
    let anterior = fs::read_to_string(ruta).unwrap_or_default();
    if let Some(modelos) = datos.as_object() {
        for modelo in modelos.keys() {
            if let Some((_, contexto)) = reemplazo.filter(|(ident, _)| modelo == ident) {
                reemplazar_contexto(&mut serializado, modelo, &contexto.texto());
            } else if let Some(valor) = contexto_entero_crudo(&anterior, modelo) {
                reemplazar_contexto(&mut serializado, modelo, &valor);
            }
        }
    }
    fs::create_dir_all(posix::directorio(ruta)).map_err(|error| de_io(&error))?;
    let temporal = format!("{ruta}.{}.tmp", std::process::id());
    fs::write(&temporal, serializado).map_err(|error| de_io(&error))?;
    fs::rename(&temporal, ruta).map_err(|error| de_io(&error))
}

fn guardar_cambio(
    ruta: &str,
    datos: &Value,
    ident: &str,
    contexto: Entero,
) -> Result<(), ErrorComparativa> {
    guardar_cambios(ruta, datos, Some((ident, contexto)))
}

enum OrdenesReversion {
    Rechazada(String),
    ContextoFallido(String, String),
    Completa(String, String),
}

enum VeredictoReversion {
    Confirmada,
    NoConfirmada,
}

struct DatosReversion {
    motor: Value,
    motor_txt: String,
    contexto: Value,
    contexto_ent: Entero,
    motor_vigente: String,
    cambios: Value,
}

fn preparar_reversion(
    rutas: &RutasBrida,
    ident: &str,
    anterior: &Value,
) -> Result<DatosReversion, ErrorComparativa> {
    let motor = obtener(anterior, "motor")?;
    let motor_txt = if verdadero(Some(&motor)) {
        texto_py(&motor)
    } else {
        String::new()
    };
    let contexto = obtener(anterior, "contexto")?;
    let contexto_ent = if verdadero(Some(&contexto)) {
        entero_py(&contexto)?
    } else {
        Entero::Exacto(i128::from(CONTEXTO_MINIMO))
    };
    let ruta_cambios = cambios(rutas);
    let cambios = no_vacio(leer(&ruta_cambios).as_ref());
    let cambio_actual = obtener(&cambios, ident)?;
    let cambio_actual = if verdadero(Some(&cambio_actual)) {
        cambio_actual
    } else {
        json!({})
    };
    let motor_vigente = obtener(&cambio_actual, "motor")?;
    let motor_vigente = if verdadero(Some(&motor_vigente)) {
        texto_py(&motor_vigente)
    } else {
        String::new()
    };
    Ok(DatosReversion {
        motor,
        motor_txt,
        contexto,
        contexto_ent,
        motor_vigente,
        cambios,
    })
}

fn resultado_reversion(
    estado: &str,
    motivo: &str,
    salida: Value,
    veredicto: &VeredictoReversion,
) -> Map<String, Value> {
    let mut resultado = Map::new();
    resultado.insert("estado".to_owned(), Value::from(estado));
    resultado.insert("motivo".to_owned(), Value::from(motivo));
    resultado.insert("salida".to_owned(), salida);
    resultado.insert(
        "ok".to_owned(),
        Value::from(matches!(veredicto, &VeredictoReversion::Confirmada)),
    );
    resultado
}

fn reversion_sin_cambio(
    rutas: &RutasBrida,
    deps: &Deps,
    ident: &str,
    anterior: &Value,
    motor: &str,
    contexto: Entero,
) -> bool {
    let coincide =
        motor_contexto_vigente(rutas, ident).is_some_and(|(motor_real, contexto_real)| {
            motor_real == motor && contexto_real.texto() == contexto.texto()
        });
    if coincide {
        auditar(
            rutas,
            deps,
            "revertir-sin-cambio",
            [
                ("modelo", Value::from(ident)),
                ("motivo", Value::from(MOTIVO_CAIDO)),
                ("anterior", anterior.clone()),
            ],
        );
    }
    coincide
}

fn ejecutar_ordenes_reversion(
    rutas: &RutasBrida,
    deps: &Deps,
    ident: &str,
    anterior: &Value,
    motor: &str,
    motor_vigente: &str,
    contexto: &str,
) -> Result<OrdenesReversion, ErrorComparativa> {
    let control = orden_propia(rutas, "modelos-control");
    let orden = |argumentos: &[&str]| {
        let mut argv = vec![control.clone()];
        argv.extend(argumentos.iter().map(|argumento| (*argumento).to_owned()));
        sprint(deps, &argv)
    };
    let (ok_motor, salida_motor) = orden(&["motor", ident, motor, motor_vigente, "auto"])?;
    if !ok_motor {
        auditar(
            rutas,
            deps,
            "revertir-rechazado",
            [
                ("modelo", Value::from(ident)),
                ("motivo", Value::from(MOTIVO_CAIDO)),
                ("anterior", anterior.clone()),
            ],
        );
        log(
            rutas,
            deps,
            &format!(
                "{ident}: la vuelta al motor anterior fue rechazada por el compare-and-swap; no se anuncia ni se toca el contexto"
            ),
        );
        return Ok(OrdenesReversion::Rechazada(salida_motor));
    }
    let (ok_contexto, salida_contexto) = orden(&["contexto", ident, contexto, "auto"])?;
    if !ok_contexto {
        auditar(
            rutas,
            deps,
            "revertir-contexto-fallido",
            [
                ("modelo", Value::from(ident)),
                ("motivo", Value::from(MOTIVO_CAIDO)),
                ("anterior", anterior.clone()),
            ],
        );
        log(
            rutas,
            deps,
            &format!("{ident}: volvió al motor anterior, pero no se pudo restaurar el contexto"),
        );
        return Ok(OrdenesReversion::ContextoFallido(
            salida_motor,
            salida_contexto,
        ));
    }
    Ok(OrdenesReversion::Completa(salida_motor, salida_contexto))
}

fn guardar_reversion(
    rutas: &RutasBrida,
    deps: &Deps,
    ident: &str,
    datos: &mut Value,
    motor: &str,
    contexto: Entero,
) -> Result<(), ErrorComparativa> {
    let ruta = cambios(rutas);
    if contiene(datos, ident)? {
        let Value::Object(mapa) = datos else {
            return Err(ErrorComparativa::nuevo(
                "TypeError",
                "índices de lista o texto",
            ));
        };
        let Some(Value::Object(cambio)) = mapa.get_mut(ident) else {
            return Err(ErrorComparativa::nuevo("AttributeError", "update"));
        };
        cambio.insert("motor".to_owned(), Value::from(motor));
        cambio.insert("contexto".to_owned(), valor_entero(contexto));
        cambio.insert("estado".to_owned(), Value::from("revertido"));
        cambio.insert("motivo".to_owned(), Value::from(MOTIVO_CAIDO));
        cambio.insert("fecha".to_owned(), json!((deps.ahora)()));
        guardar_cambio(&ruta, datos, ident, contexto)?;
    }
    Ok(())
}

fn finalizar_reversion(
    rutas: &RutasBrida,
    deps: &Deps,
    ident: &str,
    anterior: &Value,
    mut datos: DatosReversion,
    salidas: (String, String),
) -> Result<Map<String, Value>, ErrorComparativa> {
    let (salida_motor, salida_contexto) = salidas;
    let salida = json!([salida_motor, salida_contexto]);
    guardar_reversion(
        rutas,
        deps,
        ident,
        &mut datos.cambios,
        &datos.motor_txt,
        datos.contexto_ent,
    )?;
    if let Err(error) = registrar_par_vigilante(rutas, ident, &datos.motor_txt) {
        auditar(
            rutas,
            deps,
            "revertir-par-fallido",
            [
                ("modelo", Value::from(ident)),
                ("error", Value::from(error.tipo())),
            ],
        );
        log(
            rutas,
            deps,
            &format!(
                "{ident}: se restauró el motor, pero no se pudo registrar el par del vigilante ({})",
                error.tipo()
            ),
        );
        return Ok(resultado_reversion(
            "revertido",
            MOTIVO_CAIDO,
            salida,
            &VeredictoReversion::NoConfirmada,
        ));
    }
    let contexto_aviso = if verdadero(Some(&datos.contexto)) {
        datos.contexto_ent
    } else {
        Entero::Exacto(0)
    };
    let kib = contexto_aviso.entre_1024();
    let texto = format!(
        "{ident}: vuelta a {} con {kib}K ({MOTIVO_CAIDO})",
        texto_py(&datos.motor),
    );
    avisar(
        rutas,
        deps,
        &format!("revertido:{ident}:{}", trunc((deps.ahora)())),
        &texto,
    )?;
    auditar(
        rutas,
        deps,
        "revertido",
        [
            ("modelo", Value::from(ident)),
            ("motivo", Value::from(MOTIVO_CAIDO)),
            ("anterior", anterior.clone()),
        ],
    );
    log(
        rutas,
        deps,
        &format!(
            "{ident}: vuelto a {} ({MOTIVO_CAIDO})",
            texto_py(&datos.motor)
        ),
    );
    Ok(resultado_reversion(
        "revertido",
        MOTIVO_CAIDO,
        salida,
        &VeredictoReversion::Confirmada,
    ))
}

/// `revertir(ident, anterior)`: compara, aplica ambos valores y registra la vuelta completa.
fn revertir(
    rutas: &RutasBrida,
    deps: &Deps,
    ident: &str,
    anterior: &Value,
) -> Result<Map<String, Value>, ErrorComparativa> {
    let datos = preparar_reversion(rutas, ident, anterior)?;
    if reversion_sin_cambio(
        rutas,
        deps,
        ident,
        anterior,
        &datos.motor_txt,
        datos.contexto_ent,
    ) {
        let mut resultado = resultado_reversion(
            "revertido",
            MOTIVO_CAIDO,
            json!([]),
            &VeredictoReversion::Confirmada,
        );
        resultado.insert("sin_cambio".to_owned(), Value::from(true));
        return Ok(resultado);
    }
    let contexto_txt = datos.contexto_ent.texto();
    let salidas = match ejecutar_ordenes_reversion(
        rutas,
        deps,
        ident,
        anterior,
        &datos.motor_txt,
        &datos.motor_vigente,
        &contexto_txt,
    )? {
        OrdenesReversion::Rechazada(salida) => {
            return Ok(resultado_reversion(
                "revertido",
                MOTIVO_CAIDO,
                json!([salida]),
                &VeredictoReversion::NoConfirmada,
            ));
        }
        OrdenesReversion::ContextoFallido(salida_motor, salida_contexto) => {
            return Ok(resultado_reversion(
                "reversion_incompleta",
                MOTIVO_CAIDO,
                json!([salida_motor, salida_contexto]),
                &VeredictoReversion::NoConfirmada,
            ));
        }
        OrdenesReversion::Completa(salida_motor, salida_contexto) => {
            (salida_motor, salida_contexto)
        }
    };
    finalizar_reversion(rutas, deps, ident, anterior, datos, salidas)
}

/// `confirmar_cambio(ident)`: el cambio pasó su ventana respondiendo.
fn confirmar_cambio(rutas: &RutasBrida, deps: &Deps, ident: &str) -> Result<(), ErrorComparativa> {
    let ruta = cambios(rutas);
    let mut datos = no_vacio(leer(&ruta).as_ref());
    let cambio = no_vacio(Some(&obtener(&datos, ident)?));
    if obtener(&cambio, "estado")?.as_str() != Some("activo") {
        return Ok(());
    }
    if let Some(Value::Object(cambio)) = datos.as_object_mut().and_then(|m| m.get_mut(ident)) {
        cambio.insert("estado".to_owned(), Value::from("confirmado"));
        cambio.insert("fecha".to_owned(), json!((deps.ahora)()));
    }
    guardar_cambios(&ruta, &datos, None)?;
    auditar(rutas, deps, "confirmado", [("modelo", Value::from(ident))]);
    Ok(())
}

/// `avisar(clave, texto)`: guarda el aviso una sola vez por clave y lo notifica.
fn avisar(
    rutas: &RutasBrida,
    deps: &Deps,
    clave: &str,
    texto: &str,
) -> Result<(), ErrorComparativa> {
    let ruta = avisos(rutas);
    let mut pendientes = leer(&ruta).unwrap_or_else(|| json!({}));
    if contiene(&pendientes, clave)? {
        return Ok(());
    }
    let Value::Object(mapa) = &mut pendientes else {
        return Err(ErrorComparativa::nuevo(
            "TypeError",
            "no admite asignar por clave",
        ));
    };
    mapa.insert(
        clave.to_owned(),
        json!({"texto": cortar(texto, 400), "fecha": (deps.ahora)()}),
    );
    guardar(&ruta, &pendientes)?;
    (deps.notificar)(&cortar(texto, 220));
    Ok(())
}

/// `auditar(evento, **campos)`: una línea JSON en `comparativas.jsonl`; sus fallos no cuentan.
fn auditar<const N: usize>(
    rutas: &RutasBrida,
    deps: &Deps,
    evento: &str,
    campos: [(&str, Value); N],
) {
    let mut linea = Map::new();
    linea.insert("fecha".to_owned(), Value::from(hora_local((deps.ahora)())));
    linea.insert("evento".to_owned(), Value::from(evento));
    for (clave, valor) in campos {
        linea.insert(clave.to_owned(), valor);
    }
    let _ = fs::create_dir_all(rutas.raiz_estado()).and_then(|()| {
        fs::OpenOptions::new()
            .append(true)
            .create(true)
            .open(en_estado(rutas, "comparativas.jsonl"))?
            .write_all(format!("{}\n", json_py::volcar(&Value::Object(linea))).as_bytes())
    });
}

/// `log(msg)`: la línea con la hora local, por la salida y al registro (que rota a `.1` al pasar
/// de 2 MiB); los fallos del registro no cuentan.
fn log(rutas: &RutasBrida, deps: &Deps, mensaje: &str) {
    let linea = format!("[{}] {mensaje}", hora_local((deps.ahora)()));
    (deps.imprimir)(&linea);
    let ruta = rutas.log_comparativa();
    let _ = fs::create_dir_all(posix::directorio(&ruta)).and_then(|()| {
        if fs::metadata(&ruta).is_ok_and(|m| m.is_file() && m.len() > MAX_LOG) {
            fs::rename(&ruta, format!("{ruta}.1"))?;
        }
        fs::OpenOptions::new()
            .append(true)
            .create(true)
            .open(&ruta)?
            .write_all(format!("{linea}\n").as_bytes())
    });
}

/// `sprint(cmd)`: si acabó con 0 y lo último de su salida (o de sus errores), recortado a 300
/// caracteres; el nombre de la excepción si no llegó a acabar.
fn sprint(deps: &Deps, argv: &[String]) -> Result<(bool, String), ErrorComparativa> {
    let salida = match (deps.orden)(argv) {
        Ok(salida) => salida,
        Err(tipo) => return Ok((false, tipo.to_owned())),
    };
    // `text=True`: los dos flujos se decodifican (y lanzan si no son UTF-8) con saltos universales.
    let decodificar = |bytes: &[u8]| {
        std::str::from_utf8(bytes)
            .map(|t| t.replace("\r\n", "\n").replace('\r', "\n"))
            .map_err(|e| ErrorComparativa::nuevo("UnicodeDecodeError", e.to_string()))
    };
    let stdout = decodificar(&salida.stdout)?;
    let stderr = decodificar(&salida.stderr)?;
    let texto = if stdout.is_empty() { stderr } else { stdout };
    let limpio = texto.trim_matches(espacio_py);
    let total = limpio.chars().count();
    let ultimo: String = limpio.chars().skip(total.saturating_sub(300)).collect();
    Ok((salida.codigo == Some(0), ultimo))
}

/// `guardar(ruta, datos)`: temporal `.{pid}.tmp` junto al destino, JSON con `indent=1` y
/// `os.replace`.
fn guardar(ruta: &str, datos: &Value) -> Result<(), ErrorComparativa> {
    fs::create_dir_all(posix::directorio(ruta)).map_err(|e| de_io(&e))?;
    let temporal = format!("{ruta}.{}.tmp", std::process::id());
    fs::write(&temporal, json_py::volcar_con_sangria(datos, 1)).map_err(|e| de_io(&e))?;
    fs::rename(&temporal, ruta).map_err(|e| de_io(&e))
}

/// `leer(ruta, defecto)`: el JSON del archivo, o `None` (el defecto) si no se lee o no es JSON.
/// `NaN` e `Infinity`, que `guardar` nunca escribe, cuentan como JSON roto; un entero de más de
/// 64 bits se lee como flotante.
fn leer(ruta: &str) -> Option<Value> {
    serde_json::from_slice(&fs::read(ruta).ok()?).ok()
}

/// `valor or {}`.
fn no_vacio(valor: Option<&Value>) -> Value {
    match valor {
        Some(v) if verdadero(Some(v)) => v.clone(),
        _ => json!({}),
    }
}

/// `valor.get(clave)`: `None` de Python si falta; `AttributeError` si no es un diccionario.
fn obtener(valor: &Value, clave: &str) -> Result<Value, ErrorComparativa> {
    match valor {
        Value::Object(mapa) => Ok(mapa.get(clave).cloned().unwrap_or(Value::Null)),
        otro => Err(sin_metodo(otro, "get")),
    }
}

/// `clave in contenedor`: clave de un diccionario, elemento de una lista o trozo de un texto;
/// `TypeError` con lo que no se recorre.
fn contiene(contenedor: &Value, clave: &str) -> Result<bool, ErrorComparativa> {
    match contenedor {
        Value::Object(mapa) => Ok(mapa.contains_key(clave)),
        Value::Array(lista) => Ok(lista.iter().any(|v| v.as_str() == Some(clave))),
        Value::String(texto) => Ok(texto.contains(clave)),
        otro => Err(ErrorComparativa::nuevo(
            "TypeError",
            format!("argument of type '{}' is not iterable", tipo_py(otro)),
        )),
    }
}

/// El `AttributeError` de llamar a un método de diccionario sobre otra cosa.
fn sin_metodo(valor: &Value, metodo: &str) -> ErrorComparativa {
    ErrorComparativa::nuevo(
        "AttributeError",
        format!("'{}' object has no attribute '{metodo}'", tipo_py(valor)),
    )
}

/// El nombre del tipo de Python de un valor JSON.
fn tipo_py(valor: &Value) -> &'static str {
    match valor {
        Value::Null => "NoneType",
        Value::Bool(_) => "bool",
        Value::Number(n) if n.is_f64() => "float",
        Value::Number(_) => "int",
        Value::String(_) => "str",
        Value::Array(_) => "list",
        Value::Object(_) => "dict",
    }
}

/// `int(valor)` de un valor verdadero: entero exacto o flotante sin decimales.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Entero {
    Exacto(i128),
    /// Un flotante ya truncado, fuera del rango de `i128`.
    Grande(f64),
}

impl Entero {
    /// `str(int(valor))`.
    fn texto(self) -> String {
        match self {
            Self::Exacto(n) => n.to_string(),
            Self::Grande(f) => format!("{f:.0}"),
        }
    }

    /// `str(int(valor) // 1024)`, con la división entera hacia abajo de Python.
    fn entre_1024(self) -> String {
        match self {
            Self::Exacto(n) => n.div_euclid(1024).to_string(),
            Self::Grande(f) => format!("{:.0}", (f / 1024.0).floor()),
        }
    }
}

/// `int(valor)`: los enteros tal cual, los flotantes truncados, `True` como 1 y los textos con la
/// sintaxis de `int()` (cifras ASCII).
fn entero_py(valor: &Value) -> Result<Entero, ErrorComparativa> {
    let invalido = || {
        ErrorComparativa::nuevo(
            "ValueError",
            format!("invalid literal for int(): {}", texto_py(valor)),
        )
    };
    match valor {
        Value::Bool(b) => Ok(Entero::Exacto(i128::from(*b))),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                return Ok(Entero::Exacto(i128::from(i)));
            }
            if let Some(u) = n.as_u64() {
                return Ok(Entero::Exacto(i128::from(u)));
            }
            let f = n.as_f64().unwrap_or(0.0).trunc();
            Ok(format!("{f:.0}")
                .parse::<i128>()
                .map_or(Entero::Grande(f), Entero::Exacto))
        }
        Value::String(texto) => {
            let limpio = texto.trim_matches(espacio_py);
            let (signo, cifras) = match limpio.strip_prefix('-') {
                Some(resto) => (-1, resto),
                None => (1, limpio.strip_prefix('+').unwrap_or(limpio)),
            };
            let b = cifras.as_bytes();
            let bien = b.first().is_some_and(u8::is_ascii_digit)
                && b.last().is_some_and(u8::is_ascii_digit)
                && b.iter().all(|c| c.is_ascii_digit() || *c == b'_')
                && !cifras.contains("__");
            if !bien {
                return Err(invalido());
            }
            cifras
                .replace('_', "")
                .parse::<i128>()
                .map(|n| Entero::Exacto(signo * n))
                .map_err(|_| invalido())
        }
        Value::Null | Value::Array(_) | Value::Object(_) => Err(ErrorComparativa::nuevo(
            "TypeError",
            format!(
                "int() argument must be a string or a number, not '{}'",
                tipo_py(valor)
            ),
        )),
    }
}

/// `float(valor)`: los números tal cual, `True` como 1 y los textos con la sintaxis de `float()`
/// (espacios alrededor, guiones bajos entre cifras, `inf` y `nan`).
fn flotante_py(valor: &Value) -> Result<f64, ErrorComparativa> {
    match valor {
        Value::Bool(b) => Ok(f64::from(u8::from(*b))),
        Value::Number(n) => Ok(n.as_f64().unwrap_or(0.0)),
        Value::String(texto) => {
            let invalido = || {
                ErrorComparativa::nuevo(
                    "ValueError",
                    format!("could not convert string to float: {}", texto_py(valor)),
                )
            };
            let limpio = texto.trim_matches(espacio_py);
            let chars: Vec<char> = limpio.chars().collect();
            let guiones_bien = chars.iter().enumerate().all(|(i, c)| {
                *c != '_'
                    || (i > 0
                        && chars[i - 1].is_ascii_digit()
                        && chars.get(i + 1).is_some_and(char::is_ascii_digit))
            });
            // Las cifras que no son ASCII, que `float()` sí convierte, no las admite `parse`.
            if !guiones_bien {
                return Err(invalido());
            }
            limpio
                .replace('_', "")
                .parse::<f64>()
                .map_err(|_| invalido())
        }
        Value::Null | Value::Array(_) | Value::Object(_) => Err(ErrorComparativa::nuevo(
            "TypeError",
            format!(
                "float() argument must be a string or a real number, not '{}'",
                tipo_py(valor)
            ),
        )),
    }
}

/// `int(segundos)`: truncado hacia cero.
fn trunc(segundos: f64) -> String {
    format!("{:.0}", segundos.trunc())
}

/// `time.strftime("%F %T")` de ese instante, en hora local.
fn hora_local(segundos: f64) -> String {
    format!("{:.0}", segundos.floor())
        .parse::<i64>()
        .ok()
        .and_then(|entero| jiff::Timestamp::from_second(entero).ok())
        .map_or_else(String::new, |instante| {
            instante
                .to_zoned_datetime(jiff::tz::TimeZone::system())
                .strftime("%F %T")
                .to_string()
        })
}

/// `texto[:n]`, por caracteres.
fn cortar(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}

/// `str.isspace()` de Python: los espacios de Unicode y los separadores `\x1c`–`\x1f`.
fn espacio_py(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn enteros_y_flotantes_como_python() {
        let e = |v: Value| entero_py(&v).map(Entero::texto).map_err(|e| e.tipo());
        assert_eq!(e(json!(" +1_024 ")), Ok("1024".to_owned()));
        assert_eq!(e(json!("1__0")), Err("ValueError"));
        assert_eq!(e(json!("0x10")), Err("ValueError"));
        assert_eq!(e(json!(-1.9)), Ok("-1".to_owned()));
        assert_eq!(e(json!(true)), Ok("1".to_owned()));
        assert_eq!(e(json!([1])), Err("TypeError"));
        assert_eq!(e(json!(1e40)), Ok(format!("{:.0}", 1e40_f64)));
        assert_eq!(
            entero_py(&json!(-1)).map(Entero::entre_1024),
            Ok("-1".to_owned())
        );
        let f = |v: Value| flotante_py(&v).map_err(|e| e.tipo());
        assert_eq!(f(json!(" 1_0.5\n")), Ok(10.5));
        assert_eq!(f(json!("1_")), Err("ValueError"));
        assert!(f(json!("-Infinity")).is_ok_and(|x| x == f64::NEG_INFINITY));
        assert!(f(json!("nan")).is_ok_and(f64::is_nan));
        assert_eq!(f(json!({})), Err("TypeError"));
    }

    #[test]
    fn pertenencia_y_metodos_como_python() {
        assert_eq!(contiene(&json!("revertido:a"), "a"), Ok(true));
        assert_eq!(contiene(&json!(["a", 1]), "a"), Ok(true));
        assert_eq!(
            contiene(&json!(3), "a").map_err(|e| e.tipo()),
            Err("TypeError")
        );
        assert_eq!(
            obtener(&json!([1]), "x").map_err(|e| e.tipo()),
            Err("AttributeError")
        );
        assert_eq!(obtener(&json!({}), "x"), Ok(Value::Null));
    }

    #[test]
    fn puertos_con_que_el_original_conecta() {
        for (puerto, esperado) in [
            (json!(8080), Some(8080)),
            (json!("65535"), Some(65535)),
            (json!(0), None),
            (json!("0"), None),
            (json!(65536), None),
            (json!(80.0), None),
            (json!(true), None),
            (json!(""), None),
            (json!("+80"), None),
            (json!(" 80"), None),
            (json!("٨٠"), None),
        ] {
            assert_eq!(numero_de_puerto(&puerto), esperado, "{puerto}");
        }
    }

    #[test]
    fn confirmar_solo_lo_que_sigue_activo() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("comparativa");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let deps = Deps {
            ahora: Arc::new(|| 5.0),
            ..Deps::reales()
        };
        let ruta = cambios(&rutas);
        guardar(&ruta, &json!({"m": {"estado": "revertido"}})).expect("guardar");
        let antes = fs::read(&ruta).expect("leer");
        assert_eq!(confirmar_cambio(&rutas, &deps, "m"), Ok(()));
        assert_eq!(fs::read(&ruta).expect("leer"), antes);
        assert!(!fs::exists(en_estado(&rutas, "comparativas.jsonl")).expect("exists"));
        guardar(&ruta, &json!({"m": {"estado": "activo"}})).expect("guardar");
        assert_eq!(confirmar_cambio(&rutas, &deps, "m"), Ok(()));
        assert_eq!(
            leer(&ruta),
            Some(json!({"m": {"estado": "confirmado", "fecha": 5.0}}))
        );
    }

    #[test]
    fn cortes_por_caracteres() {
        assert_eq!(cortar("ñandú", 2), "ña");
        assert_eq!(trunc(-1.5), "-1");
    }
}
