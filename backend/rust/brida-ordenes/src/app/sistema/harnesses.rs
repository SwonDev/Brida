//! `estado_sistema.harnesses()`: las instancias locales de `instancias.json`, cada una con su sonda
//! (el puerto, `/health`, `/slots`, las rutas validadas, el PID y las fuentes locales) dentro de un
//! plazo común de 1,2 s. Cada sonda corre en su hilo y escribe su propio objeto; solo se copian las
//! que terminan antes del plazo, y las demás salen con la plantilla estática.
//!
//! Que el PID del fichero sea el gestor ya no se mira en su línea de órdenes, sino en quién escucha
//! en el puerto de la instancia: nunca se lee el entorno ni los argumentos de un proceso.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use brida_nucleo::estado::Fallo;
use brida_nucleo::libproc::escucha_el_proceso;
use brida_nucleo::{RutasBrida, json_py, montajes, util};
use serde_json::{Map, Value, json};

use crate::app::estado_app::{iso_utc, marca, mtime};
use crate::app::recursos_locales::unir;
use crate::modelos_control::menu::{entero_py, json_de_respuesta};
use crate::modelos_control::recomendaciones::fechas;
use crate::py;

/// `VERSION` del contrato de `estado_sistema`.
const VERSION_CONTRATO: u8 = 1;
/// `presupuesto` y `max_instancias` por defecto.
const PRESUPUESTO: Duration = Duration::from_millis(1200);
const MAX_INSTANCIAS: usize = 12;
/// El tramo máximo de cada paso de red de `_http_plazo`.
const TRAMO: Duration = Duration::from_millis(200);
/// `procesos.escucha(puerto)`: el plazo del `connect`.
const ESPERA_ESCUCHA: Duration = Duration::from_millis(50);
/// `_http_plazo`: una respuesta de más de esto no cuenta.
const TOPE_HTTP: usize = 1_000_000;
/// `_ultimas_peticiones`: solo se lee la cola del registro.
const COLA_PETICIONES: u64 = 512 * 1024;
/// `_SUFIJOS`: el sufijo que exige cada clase de ruta.
const SUFIJOS: [(&str, &str); 3] = [("pid", ".pid"), ("socket", ".sock"), ("log", ".log")];

/// Lo que el original da donde esta versión no puede seguir: su error genérico o la orden
/// entera.
type Paso<T> = Result<T, Fallo>;

/// La última petición de una instancia en `peticiones.jsonl`.
struct Peticion {
    ts: Value,
    valor: f64,
    modelo: Option<String>,
}

/// Lo que comparte cada sonda: las raíces conocidas, el registro de conexiones y el plazo.
struct Contexto {
    raices: Vec<String>,
    home: String,
    cwd: String,
    conexiones: String,
    registro: Value,
    capturado: String,
    limite: Instant,
    cancelar: AtomicBool,
}

impl Contexto {
    /// `en_plazo()`.
    fn en_plazo(&self) -> bool {
        !self.cancelar.load(Ordering::Relaxed) && Instant::now() < self.limite
    }

    /// Lo que queda del plazo, o `None` si ya venció.
    fn restante(&self) -> Option<Duration> {
        self.limite
            .checked_duration_since(Instant::now())
            .filter(|r| !r.is_zero())
    }
}

/// `harnesses()`: `{version_contrato, capturado, instancias, error}`.
///
/// # Errors
///
/// `Excepcion` si `instancias.json` es verdadero y no es un objeto; `Original` donde solo el
/// original da lo mismo.
pub(super) fn harnesses(rutas: &RutasBrida) -> Paso<Map<String, Value>> {
    let capturado = iso_utc(jiff::Timestamp::now());
    let instancias = rutas.instancias();
    let registro = match py::leer_json(&instancias)? {
        Some(Value::Object(mapa)) => mapa,
        // `reg.items()` de algo que no es un objeto.
        Some(valor) if json_py::verdadero(Some(&valor)) => return Err(Fallo::excepcion()),
        _ => Map::new(),
    };
    let ultimas = ultimas_peticiones(&rutas.estado("peticiones.jsonl"))?;
    let marca_registro = match mtime(&instancias) {
        Some(t) => Value::from(iso_utc(marca(t)?)),
        None => Value::Null,
    };
    let entorno = rutas.entorno();
    let contexto = Arc::new(Contexto {
        raices: raices_conocidas(rutas),
        home: entorno.home_para_expandir().to_owned(),
        cwd: entorno.cwd().to_owned(),
        conexiones: rutas.estado("conexiones.json"),
        registro: marca_registro,
        capturado: capturado.clone(),
        limite: Instant::now() + PRESUPUESTO,
        cancelar: AtomicBool::new(false),
    });
    let mut elegidos: Vec<(&String, &Map<String, Value>)> = registro
        .iter()
        .filter_map(|(ident, cfg)| cfg.as_object().map(|cfg| (ident, cfg)))
        .collect();
    elegidos.sort_by(|a, b| a.0.cmp(b.0));
    elegidos.truncate(MAX_INSTANCIAS);
    // La plantilla de cada instancia, con su última petición: es lo que sale si su sonda no acaba a
    // tiempo (`tarde`) y la base de lo que devuelve.
    let mut plantillas = Vec::with_capacity(elegidos.len());
    for (ident, cfg) in &elegidos {
        let peticion = ultimas.get(ident.as_str());
        plantillas.push(desconocida(ident, cfg, &contexto.registro, peticion)?);
    }
    let (emisor, receptor) = mpsc::channel();
    for (i, ((ident, cfg), plantilla)) in elegidos.iter().zip(&plantillas).enumerate() {
        let (ident, cfg, plantilla) = ((*ident).clone(), (*cfg).clone(), plantilla.clone());
        let (contexto, emisor) = (Arc::clone(&contexto), emisor.clone());
        // Un hilo suelto por sonda: una tardía no retiene la respuesta (el original las deja como
        // hilos demonio).
        std::thread::spawn(move || {
            let dto = sonda(&contexto, &ident, &cfg, plantilla);
            let _ = emisor.send((i, dto, Instant::now()));
        });
    }
    drop(emisor);
    let mut sondeos: Vec<Option<Paso<Map<String, Value>>>> = vec![None; elegidos.len()];
    let mut pendientes = elegidos.len();
    while pendientes > 0 {
        let Some(espera) = contexto.restante() else {
            break;
        };
        match receptor.recv_timeout(espera) {
            Ok((i, dto, fin)) => {
                pendientes -= 1;
                if fin <= contexto.limite {
                    sondeos[i] = Some(dto);
                }
            }
            Err(_) => break,
        }
    }
    contexto.cancelar.store(true, Ordering::Relaxed);
    // Las que acabaron justo antes del plazo y aún no se habían recogido.
    while let Ok((i, dto, fin)) = receptor.try_recv() {
        if fin <= contexto.limite {
            sondeos[i] = Some(dto);
        }
    }
    let mut lista = Vec::with_capacity(plantillas.len());
    for (sondeo, plantilla) in sondeos.into_iter().zip(plantillas) {
        lista.push(Value::Object(match sondeo {
            Some(dto) => dto?,
            None => plantilla,
        }));
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    salida.insert("capturado".to_owned(), Value::from(capturado));
    salida.insert("instancias".to_owned(), Value::Array(lista));
    salida.insert("error".to_owned(), Value::Null);
    Ok(salida)
}

/// `_raices_conocidas()`: las carpetas en las que puede estar un PID, un socket o un registro.
fn raices_conocidas(rutas: &RutasBrida) -> Vec<String> {
    let entorno = rutas.entorno();
    let home = entorno.expandir("~");
    [
        ".minimax",
        ".omp",
        ".gentle-shell",
        ".config/modelos-locales",
    ]
    .iter()
    .map(|r| unir(&home, r))
    .chain(std::iter::once(rutas.raiz_estado().to_owned()))
    .collect()
}

/// `_instancia_desconocida(ident, cfg, registro)` con la última petición: la plantilla estática,
/// sin validar rutas, resolver el PID ni consultar fuentes locales.
fn desconocida(
    ident: &str,
    cfg: &Map<String, Value>,
    registro: &Value,
    peticion: Option<&Peticion>,
) -> Paso<Map<String, Value>> {
    let ultima = match peticion {
        Some(p) => marca_de(Some(&p.ts))?,
        None => None,
    };
    let puerto = cfg.get("puerto").filter(|v| es_entero(v)).cloned();
    let fuente = ultima.as_ref().map(|_| "peticion");
    let modelo = peticion.and_then(|p| p.modelo.clone());
    let mut dto = Map::new();
    for (clave, valor) in [
        ("id", Value::from(ident)),
        ("backend", backend(cfg.get("backend"))),
        ("puerto", puerto.unwrap_or(Value::Null)),
        ("pid", Value::Null),
        ("pid_archivo", Value::Null),
        ("socket", Value::Null),
        ("log", Value::Null),
        ("estado", Value::from("desconocido")),
        ("modelo", Value::Null),
        ("trabajando", Value::Null),
        ("slots_activos", Value::Null),
        ("conexiones", Value::Null),
        ("registro_mtime", registro.clone()),
        ("ultima_actividad", Value::from(ultima)),
        ("actividad_fuente", Value::from(fuente)),
        ("ultimo_modelo", Value::from(modelo)),
    ] {
        dto.insert(clave.to_owned(), valor);
    }
    Ok(dto)
}

/// `_backend(valor)`: el contrato lo declara como cadena (o null), nunca como entero.
fn backend(valor: Option<&Value>) -> Value {
    match valor {
        Some(Value::Number(n)) if n.is_i64() || n.is_u64() => Value::from(n.to_string()),
        Some(Value::String(texto)) => {
            let limpio: String = texto
                .chars()
                .filter(|c| c.is_ascii_alphanumeric() || "_.:-".contains(*c))
                .take(40)
                .collect();
            if limpio.is_empty() {
                Value::Null
            } else {
                Value::from(limpio)
            }
        }
        _ => Value::Null,
    }
}

/// `isinstance(valor, int)`: los booleanos también cuentan.
fn es_entero(valor: &Value) -> bool {
    match valor {
        Value::Bool(_) => true,
        Value::Number(n) => n.is_i64() || n.is_u64(),
        _ => false,
    }
}

/// El valor de un entero de JSON (un booleano es 0 o 1); `None` si no cabe en 64 bits.
fn entero(valor: &Value) -> Option<i64> {
    match valor {
        Value::Bool(b) => Some(i64::from(*b)),
        Value::Number(n) => n.as_i64(),
        _ => None,
    }
}

/// La sonda de una instancia (`_sonda`): revalida el plazo antes de cada paso. Una excepción del
/// original deja la plantilla.
fn sonda(
    ctx: &Contexto,
    ident: &str,
    cfg: &Map<String, Value>,
    plantilla: Map<String, Value>,
) -> Paso<Map<String, Value>> {
    let puerto = cfg
        .get("puerto")
        .filter(|v| es_entero(v))
        .map(|v| entero(v).ok_or(Fallo::Original))
        .transpose()?;
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    // `bool(puerto and ping(puerto))`; un puerto fuera de rango lanza `OverflowError`.
    let puerto = match puerto.filter(|p| *p != 0) {
        None => None,
        Some(p) => match u16::try_from(p) {
            Ok(p) => Some(p).filter(|p| escucha(*p)),
            Err(_) => return Ok(plantilla),
        },
    };
    let Some(puerto) = puerto else {
        let mut dto = plantilla;
        dto.insert("estado".to_owned(), Value::from("inactivo"));
        return Ok(dto);
    };
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    let salud = leer(ctx, puerto, "/health")?;
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    let ranuras = match leer(ctx, puerto, "/slots")? {
        Some(Value::Array(lista)) => Some(lista),
        _ => None,
    };
    let mut rutas = Vec::with_capacity(3);
    for clase in ["pid", "socket", "log"] {
        if !ctx.en_plazo() {
            return Ok(plantilla);
        }
        rutas.push(validar_ruta(ctx, cfg.get(clase), clase)?);
    }
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    let pid = match &rutas[0] {
        Some(ruta) => resolver_pid(ruta)?,
        None => None,
    };
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    let conexiones = conexiones_local(&ctx.conexiones, ident)?;
    if !ctx.en_plazo() {
        return Ok(plantilla);
    }
    // `_gestor_vivo(pid, ident, puerto)`: el PID del fichero validado, o un descendiente suyo, es quien escucha en el
    // puerto de la instancia. Nunca se señaliza al proceso ni se lee su línea de órdenes.
    let confirmado = salud.as_ref().and_then(Value::as_object).is_some_and(|s| {
        s.get("status").and_then(Value::as_str) == Some("ok")
            && s.get("instancia").and_then(Value::as_str) == Some(ident)
    }) && pid
        .is_some_and(|pid| ctx.en_plazo() && escucha_el_proceso(puerto, pid) == Ok(true));
    let lectura = Lectura {
        salud,
        ranuras,
        rutas,
        pid,
        conexiones,
        confirmado,
    };
    armar(ctx, plantilla, lectura)
}

/// Lo que una sonda leyó dentro del plazo.
struct Lectura {
    salud: Option<Value>,
    ranuras: Option<Vec<Value>>,
    rutas: Vec<Option<String>>,
    pid: Option<i64>,
    conexiones: Option<Value>,
    confirmado: bool,
}

/// El DTO de una instancia sondeada: estado, actividad y la última marca con su fuente.
fn armar(
    ctx: &Contexto,
    plantilla: Map<String, Value>,
    lectura: Lectura,
) -> Paso<Map<String, Value>> {
    let Lectura {
        salud,
        ranuras,
        rutas,
        pid,
        mut conexiones,
        confirmado,
    } = lectura;
    let salud_obj = salud.as_ref().and_then(Value::as_object);
    let en_vuelo = salud_obj
        .and_then(|s| s.get("en_vuelo"))
        .filter(|v| matches!(v, Value::Number(n) if n.is_i64() || n.is_u64()))
        .map(|v| entero(v).ok_or(Fallo::Original))
        .transpose()?;
    let activas = match &ranuras {
        Some(lista) => Some(i64::try_from(lista.len()).map_err(|_| Fallo::Original)?),
        None if confirmado => en_vuelo,
        None => None,
    };
    if conexiones.is_none() && confirmado {
        // Las sesiones abiertas por los harnesses en este gestor.
        if let Some(sesiones) = salud_obj.and_then(|s| s.get("sesiones"))
            && matches!(sesiones, Value::Number(n) if n.is_i64() || n.is_u64())
            && entero(sesiones).ok_or(Fallo::Original)? >= 0
        {
            conexiones = Some(sesiones.clone());
        }
    }
    let modelo = salud_obj
        .and_then(|s| s.get("modelo"))
        .cloned()
        .unwrap_or(Value::Null);
    let trabajando = match (&ranuras, salud_obj) {
        (Some(lista), _) => Value::from(lista.iter().any(|r| {
            r.as_object()
                .is_some_and(|r| json_py::verdadero(r.get("is_processing")))
        })),
        (None, Some(s)) => Value::from(json_py::verdadero(s.get("en_vuelo"))),
        (None, None) => Value::Null,
    };
    let con_conexiones = match &conexiones {
        Some(v) => entero(v).ok_or(Fallo::Original)? > 0,
        None => false,
    };
    let estado = if confirmado || activas.unwrap_or(0) > 0 || con_conexiones {
        "activo"
    } else {
        "desconocido"
    };
    let ultima_peticion = plantilla
        .get("ultima_actividad")
        .and_then(Value::as_str)
        .map(str::to_owned);
    let mut ultima = ultima_actividad(salud_obj, ranuras.as_deref())?;
    let mut fuente = ultima.as_ref().map(|_| "gestor");
    if let Some(peticion) = ultima_peticion
        && ultima.as_ref().is_none_or(|u| peticion > *u)
    {
        ultima = Some(peticion);
        fuente = Some("peticion");
    }
    if trabajando == Value::Bool(true) {
        ultima = Some(ctx.capturado.clone());
        fuente = Some("en_curso");
    }
    let mut dto = plantilla;
    let [pid_archivo, socket, log] =
        <[Option<String>; 3]>::try_from(rutas).map_err(|_| Fallo::Original)?;
    for (clave, valor) in [
        ("pid", Value::from(pid)),
        ("pid_archivo", Value::from(pid_archivo)),
        ("socket", Value::from(socket)),
        ("log", Value::from(log)),
        ("estado", Value::from(estado)),
        ("modelo", modelo),
        ("trabajando", trabajando),
        ("slots_activos", Value::from(activas)),
        ("conexiones", conexiones.unwrap_or(Value::Null)),
        ("ultima_actividad", Value::from(ultima)),
        ("actividad_fuente", Value::from(fuente)),
    ] {
        dto.insert(clave.to_owned(), valor);
    }
    Ok(dto)
}

/// `procesos.escucha(puerto)`: algo acepta conexiones en 127.0.0.1.
fn escucha(puerto: u16) -> bool {
    TcpStream::connect_timeout(&SocketAddr::from(([127, 0, 0, 1], puerto)), ESPERA_ESCUCHA).is_ok()
}

/// `leer(fn)` con `_health` o `_slots`: `None` si el plazo ya venció.
fn leer(ctx: &Contexto, puerto: u16, ruta: &str) -> Paso<Option<Value>> {
    if ctx.cancelar.load(Ordering::Relaxed) || ctx.restante().is_none() {
        return Ok(None);
    }
    match pedir_con_plazo(ctx, puerto, ruta) {
        Some(crudo) => json_de_respuesta(&crudo),
        None => Ok(None),
    }
}

/// `_http_plazo(puerto, ruta, deadline)`: `GET` a 127.0.0.1 que recalcula su espera (como mucho
/// 0,2 s) antes de conectar, de enviar y de cada lectura; `None` si vence el plazo, falla o la
/// respuesta pasa del tope.
fn pedir_con_plazo(ctx: &Contexto, puerto: u16, ruta: &str) -> Option<Vec<u8>> {
    let tramo = || ctx.restante().map(|r| r.min(TRAMO));
    let direccion = SocketAddr::from(([127, 0, 0, 1], puerto));
    let mut conexion = TcpStream::connect_timeout(&direccion, tramo()?).ok()?;
    conexion.set_write_timeout(Some(tramo()?)).ok()?;
    let peticion = format!(
        "GET {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nAccept: application/json\r\n\
         {}Connection: close\r\n\r\n",
        crate::claves_motor::cabecera(puerto)
    );
    conexion.write_all(peticion.as_bytes()).ok()?;
    let mut crudo = Vec::new();
    let mut bloque = vec![0; 65_536];
    loop {
        conexion.set_read_timeout(Some(tramo()?)).ok()?;
        match conexion.read(&mut bloque) {
            Ok(0) => return Some(crudo),
            Ok(n) => crudo.extend_from_slice(&bloque[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(_) => return None,
        }
        if crudo.len() > TOPE_HTTP {
            return None;
        }
    }
}

/// `_validar_ruta(ruta, tipo)`: la ruta tal cual si es absoluta, lleva su sufijo y su destino real
/// cae dentro de una raíz conocida; nunca se abre ni se sigue una ruta arbitraria del JSON.
fn validar_ruta(ctx: &Contexto, ruta: Option<&Value>, clase: &str) -> Paso<Option<String>> {
    let Some(Value::String(ruta)) = ruta else {
        return Ok(None);
    };
    if !ruta.starts_with('/') {
        return Ok(None);
    }
    let sufijo = SUFIJOS.iter().find(|(c, _)| *c == clase).map(|(_, s)| *s);
    if sufijo.is_some_and(|s| !ruta.ends_with(s)) {
        return Ok(None);
    }
    // `realpath` de una ruta con un nulo lanza `ValueError`: la sonda daría su plantilla.
    if ruta.contains('\0') {
        return Err(Fallo::Original);
    }
    if montajes::inaccesible(ruta, &ctx.home, &ctx.cwd) {
        return Ok(None);
    }
    let real = util::realpath(ruta);
    for raiz in &ctx.raices {
        if montajes::inaccesible(raiz, &ctx.home, &ctx.cwd) {
            continue;
        }
        let permitida = util::realpath(raiz);
        if real == permitida || real.starts_with(&format!("{permitida}/")) {
            return Ok(Some(ruta.clone()));
        }
    }
    Ok(None)
}

/// `_resolver_pid(ruta)`: el entero que guarda el fichero validado, si es positivo.
fn resolver_pid(ruta: &str) -> Paso<Option<i64>> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Ok(None);
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(None);
    };
    let limpio = texto.trim_matches(py::espacio);
    if !limpio.is_ascii() {
        return Err(Fallo::Original);
    }
    // Un signo delante de las cifras: un negativo nunca es un PID; un positivo se lee sin el signo.
    let cifras = |t: &str| !t.is_empty() && t.bytes().all(|b| b.is_ascii_digit());
    if limpio.strip_prefix('-').is_some_and(cifras) {
        return Ok(None);
    }
    let limpio = limpio
        .strip_prefix('+')
        .filter(|t| cifras(t))
        .unwrap_or(limpio);
    Ok(entero_py(limpio.as_bytes(), 10)?.filter(|pid| *pid > 0))
}

/// `_conexiones_local(ident)`: el entero de `conexiones.json` para la instancia; ausente,
/// desconocido.
fn conexiones_local(ruta: &str, ident: &str) -> Paso<Option<Value>> {
    let Some(Value::Object(datos)) = py::leer_json(ruta)? else {
        return Ok(None);
    };
    match datos.get(ident) {
        Some(v) if es_entero(v) && entero(v).ok_or(Fallo::Original)? >= 0 => Ok(Some(v.clone())),
        _ => Ok(None),
    }
}

/// `_ultima_actividad(salud, ranuras, None)`: la marca más reciente de la salud y las ranuras.
fn ultima_actividad(
    salud: Option<&Map<String, Value>>,
    ranuras: Option<&[Value]>,
) -> Paso<Option<String>> {
    let mut marcas = Vec::new();
    let datos = salud.into_iter().chain(
        ranuras
            .unwrap_or_default()
            .iter()
            .filter_map(Value::as_object),
    );
    for dato in datos {
        for clave in ["ultima_actividad", "fecha", "actualizado", "timestamp"] {
            if let Some(marca) = marca_de(dato.get(clave))? {
                marcas.push(marca);
            }
        }
    }
    Ok(marcas.into_iter().max())
}

/// `_marca(valor)`: una marca de tiempo (segundos o ISO 8601) en UTC hasta el segundo, o `None`.
pub(super) fn marca_de(valor: Option<&Value>) -> Paso<Option<String>> {
    match valor {
        Some(Value::Bool(b)) => Ok(Some(iso_utc(marca(f64::from(u8::from(*b)))?))),
        Some(Value::Number(n)) => {
            let Some(t) = n.as_f64() else {
                return Err(Fallo::Original);
            };
            // Fuera de 1970-9999 (o con el redondeo de un entero enorme) solo el original sabe si
            // `fromtimestamp` llega.
            if !(0.0..2.5e11).contains(&t) {
                return Err(Fallo::Original);
            }
            Ok(Some(iso_utc(marca(t)?)))
        }
        Some(Value::String(texto)) => {
            if texto.trim_matches(py::espacio).is_empty() {
                return Ok(None);
            }
            Ok(fechas::fecha(valor)?.map(iso_utc))
        }
        _ => Ok(None),
    }
}

/// `_ultimas_peticiones()`: la última petición de cada instancia en la cola (512 KiB) del registro
/// del proxy, sin el texto. Lo que no se lee se salta.
fn ultimas_peticiones(ruta: &str) -> Paso<HashMap<String, Peticion>> {
    let Ok(mut archivo) = std::fs::File::open(ruta) else {
        return Ok(HashMap::new());
    };
    let Ok(tam) = archivo.metadata().map(|m| m.len()) else {
        return Ok(HashMap::new());
    };
    let desde = tam.saturating_sub(COLA_PETICIONES);
    let mut cola = Vec::new();
    if std::io::Seek::seek(&mut archivo, std::io::SeekFrom::Start(desde)).is_err()
        || archivo.read_to_end(&mut cola).is_err()
    {
        return Ok(HashMap::new());
    }
    let mut ultimas: HashMap<String, Peticion> = HashMap::new();
    let saltar = usize::from(u64::try_from(cola.len()).unwrap_or(u64::MAX) >= COLA_PETICIONES);
    for linea in lineas_universales(&cola).into_iter().skip(saltar) {
        let Some(Value::Object(d)) = cargar_linea(linea)? else {
            continue;
        };
        let Some(Value::String(instancia)) = d.get("instancia") else {
            continue;
        };
        let Some(ts) = d.get("ts") else {
            continue;
        };
        let valor = match ts {
            Value::Bool(b) => f64::from(u8::from(*b)),
            // Por encima de 2^53 la comparación con un real ya no es la de Python.
            Value::Number(n) if n.as_f64().is_some_and(|f| f.abs() < 9e15) => {
                n.as_f64().unwrap_or_default()
            }
            Value::Number(_) => return Err(Fallo::Original),
            _ => continue,
        };
        let previo = ultimas.get(instancia).map_or(0.0, |p| p.valor);
        if valor > previo {
            let modelo = d.get("modelo").and_then(Value::as_str).map(str::to_owned);
            ultimas.insert(
                instancia.clone(),
                Peticion {
                    ts: ts.clone(),
                    valor,
                    modelo,
                },
            );
        }
    }
    Ok(ultimas)
}

/// `bytes.splitlines()`: corta en `\n`, `\r` y `\r\n`.
fn lineas_universales(texto: &[u8]) -> Vec<&[u8]> {
    let mut lineas = Vec::new();
    let mut inicio = 0;
    let mut i = 0;
    while i < texto.len() {
        match texto[i] {
            b'\n' => {
                lineas.push(&texto[inicio..i]);
                inicio = i + 1;
            }
            b'\r' => {
                lineas.push(&texto[inicio..i]);
                if texto.get(i + 1) == Some(&b'\n') {
                    i += 1;
                }
                inicio = i + 1;
            }
            _ => {}
        }
        i += 1;
    }
    if inicio < texto.len() {
        lineas.push(&texto[inicio..]);
    }
    lineas
}

/// `json.loads(linea)` de unos bytes: `None` si el original lanza `ValueError`.
fn cargar_linea(linea: &[u8]) -> Paso<Option<Value>> {
    // `json.loads` detecta UTF-16 y UTF-32 por los nulos del principio.
    if linea.iter().take(4).any(|b| *b == 0) {
        return Err(Fallo::Original);
    }
    let linea = linea.strip_prefix(b"\xef\xbb\xbf").unwrap_or(linea);
    match std::str::from_utf8(linea) {
        Ok(texto) => json_py::cargar(texto),
        // `surrogatepass` admite los sustitutos codificados.
        Err(_) if linea.contains(&0xed) => Err(Fallo::Original),
        Err(_) => Ok(None),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_backend_como_el_contrato() {
        assert_eq!(backend(Some(&json!(true))), Value::Null);
        assert_eq!(backend(Some(&json!(8790))), json!("8790"));
        assert_eq!(backend(Some(&json!(1.5))), Value::Null);
        assert_eq!(
            backend(Some(&json!(" llama.cpp:b9 ñ/x "))),
            json!("llama.cpp:b9x")
        );
        assert_eq!(backend(Some(&json!("ñ ñ"))), Value::Null);
        assert_eq!(backend(Some(&json!("a".repeat(50)))), json!("a".repeat(40)));
    }

    #[test]
    fn las_lineas_como_splitlines() {
        assert_eq!(
            lineas_universales(b"a\nb\r\nc\rd\n\ne"),
            vec![&b"a"[..], b"b", b"c", b"d", b"", b"e"]
        );
        assert_eq!(lineas_universales(b""), Vec::<&[u8]>::new());
    }

    #[test]
    fn las_marcas_como_marca() {
        assert_eq!(
            marca_de(Some(&json!(true))),
            Ok(Some("1970-01-01T00:00:01+00:00".to_owned()))
        );
        assert_eq!(
            marca_de(Some(&json!(1_765_000_000.75))),
            Ok(Some("2025-12-06T05:46:40+00:00".to_owned()))
        );
        assert_eq!(
            marca_de(Some(&json!("2026-12-01T10:00:00Z"))),
            Ok(Some("2026-12-01T10:00:00+00:00".to_owned()))
        );
        assert_eq!(
            marca_de(Some(&json!("2026-12-01T10:00:00.500+02:00"))),
            Ok(Some("2026-12-01T08:00:00+00:00".to_owned()))
        );
        assert_eq!(marca_de(Some(&json!("  "))), Ok(None));
        assert_eq!(marca_de(Some(&json!("ayer"))), Ok(None));
        assert_eq!(marca_de(Some(&json!([1]))), Ok(None));
        assert_eq!(marca_de(Some(&json!(-1))), Err(Fallo::Original));
    }
}
