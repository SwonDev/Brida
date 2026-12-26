//! Lo que la barra sabe de los servidores de modelos sin tocarlos (`modelos-control` y
//! `gestor_modelos/estado.py`): el catálogo, las instancias de `mcode-servidor`, su salud, los
//! procesos que sirven modelos y cuáles de ellos quedaron sueltos.

use std::collections::HashSet;
use std::path::Path;
use std::sync::LazyLock;
use std::time::Duration;

use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::motores::ruta_salud;
use brida_nucleo::tabla_procesos::{OpcionesPs, ruta_lsof, salida_ps};
use brida_nucleo::{
    RutasBrida, estado, hardware, json_py, memoria, memoria_sistema, nombres_modelo,
};
use regex::Regex;
use serde_json::{Map, Value};

use crate::http_local::{self, Contacto, Peticion};

/// `PATRON_SERVIDOR`: procesos que son servidores de modelos, por nombre o línea de órdenes.
static PATRON_SERVIDOR: LazyLock<Regex> = LazyLock::new(|| {
    compilar(
        r"(llama-server|omlx-server|omlx serve|mlx_lm\.server|mlx_vlm\.server|mlx-server-wrapper|mlx-serve|qwg serve|strata serve|mtplx serve|mtplx\.server|sd-server|adaptador_ollama\.py|adaptador_generico\.py|mkserve|lanzador_megakernel\.py|adaptador_nanoattention\.py|nano session|mirai-aarch64-apple-darwin server)",
    )
});

/// Un intérprete de Python por su nombre de archivo (`\S*python[\d.]*$`, sin distinguir caja).
static PYTHON: LazyLock<Regex> = LazyLock::new(|| compilar(r"(?i)^\S*python[\d.]*$"));

/// `"<instancia>": {"puerto": N, "backend": M` en el código de `mcode-servidor`.
static INSTANCIA_EN_CODIGO: LazyLock<Regex> =
    LazyLock::new(|| compilar(r#""([a-z-]+)":\s*\{"puerto":\s*(\d+),\s*"backend":\s*(\d+)"#));

/// Una parte del id que es un tamaño (`7b`, `0.6b`, `270m`): va en mayúsculas.
static TAMANO: LazyLock<Regex> = LazyLock::new(|| compilar(r"^\d+(\.\d+)?[bm]$"));

/// `:<puerto>` al final de la columna NAME de `lsof`.
static PUERTO_LSOF: LazyLock<Regex> = LazyLock::new(|| compilar(r":(\d+)$"));

/// `NO_SERVIDORES`: órdenes que solo mencionan un motor (una terminal, un `tail -f`…).
const NO_SERVIDORES: &[&str] = &[
    "zsh",
    "bash",
    "sh",
    "fish",
    "tail",
    "less",
    "more",
    "cat",
    "grep",
    "rg",
    "tg",
    "awk",
    "sed",
    "vim",
    "nvim",
    "nano",
    "login",
    "sudo",
    "timeout",
    "nice",
    "caffeinate",
];

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|_| unreachable!("patrón fijo válido: {patron}"))
}

/// Una instancia de `mcode-servidor`: su nombre, el puerto de su gestor y el de su motor.
pub(crate) struct Instancia {
    pub nombre: String,
    pub puerto: i64,
    pub backend: i64,
}

/// Un proceso que sirve modelos: su PID, su memoria (el RSS o la huella, la mayor), su línea de
/// órdenes recortada y los puertos TCP en los que escucha.
pub(crate) struct Servidor {
    pub pid: i64,
    pub ram_gib: f64,
    pub orden: String,
    pub puertos: Vec<i64>,
}

/// `estado.catalogo()` si todas sus fichas tienen la forma con la que el original trabaja sin
/// lanzar: puerto entero, servicio de texto y espera numérica. `None`: responde el original.
pub(crate) fn catalogo(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let catalogo = estado::catalogo(rutas).ok()?;
    catalogo
        .values()
        .all(|spec| spec.as_object().is_some_and(ficha_valida))
        .then_some(catalogo)
}

fn ficha_valida(spec: &Map<String, Value>) -> bool {
    let puerto_bien = match spec.get("puerto") {
        Some(Value::Number(n)) => n.is_i64() || !json_py::verdadero(spec.get("puerto")),
        valor => !json_py::verdadero(valor),
    };
    let servicio_bien = matches!(spec.get("servicio"), Some(Value::String(_)))
        || !json_py::verdadero(spec.get("servicio"));
    let espera_bien = match spec.get("espera_s") {
        Some(Value::Number(n)) => n.as_f64().is_some_and(f64::is_finite),
        valor => !json_py::verdadero(valor),
    };
    puerto_bien && servicio_bien && espera_bien
}

/// El puerto de una ficha (`spec.get("puerto")`) si es verdadero.
pub(crate) fn puerto(spec: &Map<String, Value>) -> Option<i64> {
    spec.get("puerto")
        .and_then(Value::as_i64)
        .filter(|p| *p != 0)
}

/// El servicio launchd de una ficha con servidor propio.
pub(crate) fn servicio(spec: &Map<String, Value>) -> &str {
    spec.get("servicio")
        .and_then(Value::as_str)
        .unwrap_or_default()
}

/// `spec.get("propio")`.
pub(crate) fn propio(spec: &Map<String, Value>) -> bool {
    json_py::verdadero(spec.get("propio"))
}

/// `nombre_visible(ident)`: el nombre con el que la persona conoce el modelo, de chat (los de `catalogo`) o de imagen;
/// `None` si no es uno.
pub(crate) fn nombre_visible(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    ident: &str,
) -> Option<String> {
    if catalogo.contains_key(ident) {
        return Some(nombre_dicho(rutas, ident));
    }
    let modelos = modelos_imagen(rutas)?;
    let suyo = modelos.get(ident)?.as_object()?.get("nombre");
    Some(
        suyo.and_then(Value::as_str)
            .filter(|nombre| !nombre.is_empty() && *nombre != ident)
            .map_or_else(|| nombre_dicho(rutas, ident), nombres_modelo::visible),
    )
}

/// `nombre_dicho(ident)`: cómo se nombra el modelo en una frase, sin los datos que el catálogo le añade.
pub(crate) fn nombre_dicho(rutas: &RutasBrida, ident: &str) -> String {
    nombres_modelo::visible(&nombre_bonito(rutas, ident))
}

/// `nombre_bonito(ident)`: el nombre completo del catálogo o, si no lo hay, uno legible del id.
pub(crate) fn nombre_bonito(rutas: &RutasBrida, ident: &str) -> String {
    if let Some(nombre) = nombre_de_catalogo(rutas, ident) {
        return nombre;
    }
    let fijos = [
        ("inkling-2-mini", "Inkling 2 Mini"),
        ("hy4-flash", "Hy4 Flash"),
        ("sensenova-loop-9b", "SenseNova Loop 9B"),
        ("qwen3.8-flash-next", "Qwen3.8 Flash Next"),
    ];
    if let Some((_, fijo)) = fijos.iter().find(|(id, _)| *id == ident) {
        return (*fijo).to_owned();
    }
    ident
        .split('-')
        .map(|parte| {
            if TAMANO.is_match(parte) {
                parte.to_uppercase()
            } else {
                capitalizar(parte)
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// `str.capitalize()`: la primera letra en mayúscula y el resto en minúscula.
fn capitalizar(texto: &str) -> String {
    let mut letras = texto.chars();
    letras.next().map_or_else(String::new, |primera| {
        primera
            .to_uppercase()
            .chain(letras.flat_map(char::to_lowercase))
            .collect()
    })
}

fn nombre_de_catalogo(rutas: &RutasBrida, ident: &str) -> Option<String> {
    let datos: Value = serde_json::from_slice(&std::fs::read(rutas.catalogo()).ok()?).ok()?;
    let raiz = datos.as_object()?;
    let modelos = raiz.get("modelos").map_or(Some(raiz), Value::as_object)?;
    let nombre = modelos.get(ident)?.as_object()?.get("nombre")?.as_str()?;
    (!nombre.trim().is_empty()).then(|| nombre.to_owned())
}

/// `instancias()`: el registro que escribe cada gestor al arrancar o, si falta o no sirve, las que
/// declara el código de `mcode-servidor`. `None` donde el original lanzaría.
pub(crate) fn instancias(rutas: &RutasBrida) -> Option<Vec<Instancia>> {
    let registro = Path::new(rutas.home()).join(".config/modelos-locales/instancias.json");
    match std::fs::read(&registro).map(|bytes| serde_json::from_slice::<Value>(&bytes)) {
        Ok(Ok(Value::Object(mapa))) => match del_registro(&mapa) {
            Registro::Lista(lista) => return Some(lista),
            Registro::AlCodigo => {}
            Registro::Original => return None,
        },
        // Un JSON que no es un objeto: el original lanza al recorrerlo.
        Ok(Ok(_)) => return None,
        // Ilegible o no JSON: el original cae al código de `mcode-servidor`.
        Ok(Err(_)) | Err(_) => {}
    }
    let codigo = std::fs::read_to_string(orden_propia(rutas, "mcode-servidor"));
    let mut lista: Vec<Instancia> = Vec::new();
    for c in INSTANCIA_EN_CODIGO.captures_iter(&codigo.ok()?) {
        let instancia = Instancia {
            nombre: c[1].to_owned(),
            puerto: c[2].parse().ok()?,
            backend: c[3].parse().ok()?,
        };
        poner(&mut lista, instancia);
    }
    Some(lista)
}

/// Lo que da el registro de instancias.
enum Registro {
    /// Las instancias que declara.
    Lista(Vec<Instancia>),
    /// Está vacío o una entrada no sirve: el original cae al código de `mcode-servidor`.
    AlCodigo,
    /// Una forma que solo el original resuelve igual.
    Original,
}

fn del_registro(mapa: &Map<String, Value>) -> Registro {
    let mut lista = Vec::new();
    for (nombre, valor) in mapa {
        // `v["puerto"]` sobre algo que no es un dict, o sin la clave, lanza un error atrapado.
        let Some(campos) = valor.as_object() else {
            return Registro::AlCodigo;
        };
        let (Some(puerto), Some(backend)) = (campos.get("puerto"), campos.get("backend")) else {
            return Registro::AlCodigo;
        };
        match (entero(puerto), entero(backend)) {
            (Entero::Si(puerto), Entero::Si(backend)) => lista.push(Instancia {
                nombre: nombre.clone(),
                puerto,
                backend,
            }),
            (Entero::Original, _) | (_, Entero::Original) => return Registro::Original,
            _ => return Registro::AlCodigo,
        }
    }
    if lista.is_empty() {
        Registro::AlCodigo
    } else {
        Registro::Lista(lista)
    }
}

/// `int(valor)` de un valor JSON.
enum Entero {
    /// Da este entero.
    Si(i64),
    /// Lanza un error que el original atrapa (`ValueError`, `TypeError`).
    Atrapado,
    /// Una forma que solo el original resuelve igual (`1_000`, enteros de más de 64 bits…).
    Original,
}

fn entero(valor: &Value) -> Entero {
    match valor {
        Value::Bool(b) => Entero::Si(i64::from(*b)),
        Value::Number(n) => match (n.as_i64(), n.as_f64()) {
            (Some(i), _) => Entero::Si(i),
            // `int()` de un flotante trunca; uno enorme lo deja a él.
            (None, Some(x)) if x.is_finite() && x.abs() < 9.0e15 => format!("{:.0}", x.trunc())
                .parse()
                .map_or(Entero::Original, Entero::Si),
            (None, _) => Entero::Original,
        },
        Value::String(texto) => {
            let limpio = texto.trim();
            let digitos = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
            if !digitos.is_empty() && digitos.chars().all(|c| c.is_ascii_digit()) {
                limpio.parse().map_or(Entero::Original, Entero::Si)
            } else if texto.is_ascii() && !digitos.contains('_') {
                Entero::Atrapado
            } else {
                Entero::Original
            }
        }
        Value::Null | Value::Array(_) | Value::Object(_) => Entero::Atrapado,
    }
}

fn poner(lista: &mut Vec<Instancia>, instancia: Instancia) {
    if let Some(hueco) = lista.iter_mut().find(|i| i.nombre == instancia.nombre) {
        *hueco = instancia;
    } else {
        lista.push(instancia);
    }
}

/// `get(f"http://127.0.0.1:{puerto}{ruta}", plazo)`: el JSON de la respuesta o `None`.
pub(crate) fn pedir_json(puerto: i64, ruta: &str, plazo: Duration) -> Option<Value> {
    let puerto = u16::try_from(puerto).ok().filter(|p| *p != 0)?;
    http_local::json(puerto, &Peticion::get(ruta, plazo))
}

/// `post(f"http://127.0.0.1:{puerto}{ruta}")` con el cuerpo vacío; la respuesta no importa.
pub(crate) fn avisar(puerto: i64, ruta: &str, plazo: Duration) {
    if let Some(puerto) = u16::try_from(puerto).ok().filter(|p| *p != 0) {
        let _ = http_local::pedir(puerto, &Peticion::post(ruta, plazo));
    }
}

/// `/health` de un gestor o motor, con el plazo de dos segundos de la barra.
pub(crate) fn salud(puerto: i64) -> Option<Value> {
    pedir_json(puerto, "/health", Duration::from_secs(2))
}

/// [`salud`], o `Err` si alguien escucha y no contesta a tiempo: puede estar usando un modelo.
pub(super) fn salud_o_tarda(puerto: i64) -> Result<Option<Value>, Tarda> {
    let Some(puerto) = u16::try_from(puerto).ok().filter(|p| *p != 0) else {
        return Ok(None);
    };
    match http_local::preguntar(puerto, "/health", Duration::from_secs(2)) {
        Contacto::Atiende(cuerpo) => Ok(serde_json::from_slice(&cuerpo).ok()),
        Contacto::Nadie => Ok(None),
        Contacto::Tarda => Err(Tarda),
    }
}

/// Alguien escucha y no ha contestado a tiempo.
pub(super) struct Tarda;

/// El modelo que dice tener cargado una respuesta de `/health`.
pub(crate) fn modelo_de(salud: Option<&Value>) -> Option<&str> {
    salud?.as_object()?.get("modelo")?.as_str()
}

/// `util.en_vuelo_dedicado(salud, ident)`: los chats en curso hacia `ident` por su servidor dedicado
/// según el `/health` de una instancia. Un gestor de Rust atiende un modelo con servidor dedicado
/// sin ponerlo en `modelo` y lo declara en `"dedicados_en_vuelo": {"<id>": n}`. Vale 0 si la
/// instancia ya lo tiene como `modelo` (lo cuenta su `en_vuelo`), sin el campo (el gestor original
/// no lo da) o con un valor que no es un entero; nunca es negativo.
pub(crate) fn en_vuelo_dedicado(salud: Option<&Value>, ident: &str) -> i64 {
    let Some(Value::Object(h)) = salud else {
        return 0;
    };
    if h.get("modelo").and_then(Value::as_str) == Some(ident) {
        return 0;
    }
    match h
        .get("dedicados_en_vuelo")
        .and_then(Value::as_object)
        .and_then(|d| d.get(ident))
    {
        // Un entero de Python no tiene tope: el que no cabe en un `i64` sigue contando.
        Some(Value::Number(n)) => n
            .as_i64()
            .map_or_else(|| if n.is_u64() { i64::MAX } else { 0 }, |v| v.max(0)),
        _ => 0,
    }
}

/// Los modelos con algún chat en curso por su servidor dedicado según el `/health` de una
/// instancia: las claves de `dedicados_en_vuelo` que [`en_vuelo_dedicado`] cuenta.
pub(super) fn dedicados_en_vuelo(salud: Option<&Value>) -> Vec<String> {
    salud
        .and_then(|h| h.get("dedicados_en_vuelo"))
        .and_then(Value::as_object)
        .map_or_default(|d| {
            d.keys()
                .filter(|ident| en_vuelo_dedicado(salud, ident) > 0)
                .cloned()
                .collect()
        })
}

/// `servicio_activo(spec)`: tiene puerto y responde.
pub(crate) fn servicio_activo(spec: &Map<String, Value>) -> bool {
    responde(spec, Duration::from_secs(2))
}

/// Tiene puerto y contesta en la ruta de salud de su motor.
pub(super) fn responde(spec: &Map<String, Value>, plazo: Duration) -> bool {
    let ruta = ruta_salud(spec.get("motor").and_then(Value::as_str));
    puerto(spec).is_some_and(|p| pedir_json(p, ruta, plazo).is_some())
}

/// `ocupado(spec)`: algún hueco de `/slots` está procesando, o no se sabe porque no contesta a tiempo.
pub(crate) fn ocupado(spec: &Map<String, Value>) -> bool {
    let puerto = puerto(spec).and_then(|p| u16::try_from(p).ok());
    let Some(puerto) = puerto.filter(|p| *p != 0) else {
        return false;
    };
    let huecos = match http_local::preguntar(puerto, "/slots", Duration::from_secs(2)) {
        Contacto::Atiende(cuerpo) => serde_json::from_slice::<Value>(&cuerpo).ok(),
        Contacto::Nadie => None,
        Contacto::Tarda => return true,
    };
    huecos
        .as_ref()
        .and_then(Value::as_array)
        .is_some_and(|lista| {
            lista.iter().any(|hueco| {
                hueco
                    .as_object()
                    .is_some_and(|h| json_py::verdadero(h.get("is_processing")))
            })
        })
}

/// `servidores()`: los procesos que sirven modelos (por `ps`), con su memoria y los puertos en
/// los que escuchan (por `lsof`). `None` si no se puede leer la tabla de procesos o el original
/// lanzaría al leerla.
pub(crate) fn servidores(rutas: &RutasBrida, opciones: &OpcionesPs<'_>) -> Option<Vec<Servidor>> {
    servidores_con_lsof(&ruta_lsof(rutas), opciones)
}

/// Igual que [`servidores`], con la ruta de `lsof` explícita para las pruebas unitarias.
fn servidores_con_lsof(lsof: &str, opciones: &OpcionesPs<'_>) -> Option<Vec<Servidor>> {
    let tabla = salida_ps(&["ps", "-axo", "pid=,rss=,command="], opciones).ok()?;
    let mut lista: Vec<Servidor> = Vec::new();
    for linea in tabla.lines() {
        let Some([pid, rss, orden]) = partir_en_tres(linea) else {
            continue;
        };
        if PATRON_SERVIDOR.is_match(orden)
            && !orden.contains("modelos-control")
            && !no_es_servidor(orden)
        {
            let servidor = Servidor {
                pid: pid.parse().ok()?,
                ram_gib: json_py::redondear(memoria::exacto(rss.parse().ok()?)? / 1_048_576.0, 1),
                orden: orden.chars().take(160).collect(),
                puertos: Vec::new(),
            };
            // Un PID repetido sustituye al anterior en su sitio, como en el dict del original.
            match lista.iter_mut().find(|s| s.pid == servidor.pid) {
                Some(hueco) => *hueco = servidor,
                None => lista.push(servidor),
            }
        }
    }
    for servidor in &mut lista {
        if let Some(huella) = memoria_sistema::huella_gib(servidor.pid).ok()? {
            servidor.ram_gib = if huella > servidor.ram_gib {
                huella
            } else {
                servidor.ram_gib
            };
        }
    }
    if !lista.is_empty() {
        // El original lanza si `lsof` falla o vence su plazo; aquí eso es `None` y quien llama declina.
        anotar_puertos(&mut lista, lsof, opciones).ok()?;
    }
    Some(lista)
}

/// `linea.strip().split(None, 2)` cuando da tres partes; si da menos, la línea no cuenta.
fn partir_en_tres(linea: &str) -> Option<[&str; 3]> {
    let resto = linea.trim();
    let (primera, resto) = resto.split_once(char::is_whitespace)?;
    let resto = resto.trim_start();
    let (segunda, resto) = resto.split_once(char::is_whitespace)?;
    let tercera = resto.trim_start();
    (!tercera.is_empty()).then_some([primera, segunda, tercera])
}

fn no_es_servidor(orden: &str) -> bool {
    let partes: Vec<&str> = orden.split_whitespace().collect();
    let Some(programa) = partes.first() else {
        return false;
    };
    let base = programa.rsplit('/').next().unwrap_or(programa);
    if NO_SERVIDORES.contains(&base.trim_start_matches('-')) {
        return true;
    }
    PYTHON.is_match(base) && partes.iter().skip(1).take(2).any(|p| *p == "-c")
}

/// Los puertos TCP en escucha de cada proceso, con `lsof -nP -a -p <pids> -iTCP -sTCP:LISTEN`.
/// El error se propaga: el original lanza (`TimeoutExpired`/`OSError`) y quien llama declina o
/// falla igual; nunca se calla con los puertos vacíos.
fn anotar_puertos(
    lista: &mut [Servidor],
    lsof: &str,
    opciones: &OpcionesPs<'_>,
) -> Result<(), brida_nucleo::Error> {
    let pids: Vec<String> = lista.iter().map(|s| s.pid.to_string()).collect();
    let filtro = pids.join(",");
    let orden = [
        lsof,
        "-nP",
        "-a",
        "-p",
        filtro.as_str(),
        "-iTCP",
        "-sTCP:LISTEN",
    ];
    let texto = salida_ps(&orden, opciones)?;
    for linea in texto.lines().skip(1) {
        let columnas: Vec<&str> = linea.split_whitespace().collect();
        let (Some(pid), Some(nombre)) = (columnas.get(1), columnas.get(8)) else {
            continue;
        };
        let (Some(c), Ok(pid)) = (PUERTO_LSOF.captures(nombre), pid.parse::<i64>()) else {
            continue;
        };
        if let (Some(s), Ok(p)) = (lista.iter_mut().find(|s| s.pid == pid), c[1].parse()) {
            s.puertos.push(p);
        }
    }
    Ok(())
}

/// `estado()["sueltos"]`: los PID de los servidores que no son de ningún modelo del catálogo, de
/// ninguna instancia con un modelo cargado ni de ningún servicio de imagen. `None` si no se puede
/// leer la tabla de procesos.
pub(crate) fn sueltos(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    instancias: &[Instancia],
) -> Option<Vec<i64>> {
    let servidores = servidores(rutas, &OpcionesPs::default())?;
    let saludes: Vec<Option<Value>> = instancias.iter().map(|i| salud(i.puerto)).collect();
    // `estado()` calcula las opciones de contexto de cada modelo con el perfil de hardware, que
    // rehace `hardware.json` si caducó: el mismo efecto aquí.
    if !catalogo.is_empty() {
        let _ = hardware::perfil(rutas);
    }
    Some(
        sin_dueno(rutas, catalogo, instancias, &saludes, &servidores)
            .map(|s| s.pid)
            .collect(),
    )
}

/// Los servidores sin dueño conocido: ni el puerto de un modelo con servidor propio, ni el motor
/// de una instancia cuyo `/health` (en `saludes`, en el orden de `instancias`) dice tener un
/// modelo del catálogo, ni un servicio de imagen.
pub(crate) fn sin_dueno<'s>(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    instancias: &[Instancia],
    saludes: &[Option<Value>],
    servidores: &'s [Servidor],
) -> impl Iterator<Item = &'s Servidor> {
    let pid_en = |puerto: i64| dueno(servidores, puerto).map(|s| s.pid);
    let mut conocidos: HashSet<i64> = HashSet::new();
    for (ident, spec) in catalogo {
        let Some(spec) = spec.as_object() else {
            continue;
        };
        if propio(spec) {
            conocidos.extend(puerto(spec).and_then(pid_en));
            continue;
        }
        for (instancia, h) in instancias.iter().zip(saludes) {
            if modelo_de(h.as_ref()) == Some(ident.as_str()) {
                conocidos.extend(pid_en(instancia.backend));
            }
        }
    }
    if let Some(puertos) = puertos_de_imagen(rutas) {
        conocidos.extend(puertos.into_iter().filter_map(pid_en));
    }
    servidores
        .iter()
        .filter(move |s| !conocidos.contains(&s.pid))
}

/// El servidor que escucha en `puerto` (`{p: s for s in srv for p in s["puertos"]}`: el último).
pub(crate) fn dueno(servidores: &[Servidor], puerto: i64) -> Option<&Servidor> {
    servidores
        .iter()
        .rev()
        .find(|s| s.puertos.contains(&puerto))
}

/// El catálogo de los modelos de imagen (`imagen.catalogo()`); `None` donde el original lanzaría
/// (y la barra se lo traga).
pub(crate) fn catalogo_imagen(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let modelos = modelos_imagen(rutas)?;
    modelos.values().all(Value::is_object).then_some(modelos)
}

/// `imagen.catalogo()` tal cual, sin exigir que cada modelo sea un objeto: quien lo recorre en
/// orden se detiene en el primero que no lo es, donde el original lanzaría. `None` si ya lanzaría
/// al leerlo (un archivo o unos `modelos` que no son objetos).
pub(crate) fn modelos_imagen(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let datos = std::fs::read(rutas.catalogo_imagen())
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok());
    let datos = datos.filter(|d| json_py::verdadero(Some(d)));
    let Some(datos) = datos else {
        return Some(Map::new());
    };
    let modelos = datos.as_object()?.get("modelos");
    if !json_py::verdadero(modelos) {
        return Some(Map::new());
    }
    modelos?.as_object().cloned()
}

/// `imagen.puertos()`: los puertos de los servicios de imagen.
fn puertos_de_imagen(rutas: &RutasBrida) -> Option<Vec<i64>> {
    let modelos = catalogo_imagen(rutas)?;
    let mut puertos = Vec::new();
    for m in modelos.values() {
        let valor = m.get("puerto");
        if json_py::verdadero(valor) {
            let Entero::Si(puerto) = entero(valor?) else {
                return None;
            };
            puertos.push(puerto);
        }
    }
    Some(puertos)
}

/// El puerto de un modelo de imagen (`int(m.get("puerto") or 0)`); `None` si no lo tiene o el
/// original lanzaría.
pub(crate) fn puerto_de_imagen(modelo: &Value) -> Option<i64> {
    let valor = modelo.get("puerto");
    if !json_py::verdadero(valor) {
        return Some(0);
    }
    match entero(valor?) {
        Entero::Si(puerto) => Some(puerto),
        Entero::Atrapado | Entero::Original => None,
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::pruebas_falsos::Falsos;

    /// Un servidor que solo conoce `/v1/models`, como el de uzu.
    #[test]
    fn un_servicio_responde_en_la_ruta_de_su_motor() {
        use std::io::{Read as _, Write as _};

        let servidor = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let puerto = servidor.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for conexion in servidor.incoming() {
                let mut conexion = conexion.unwrap();
                let mut peticion = [0; 1024];
                let leidos = conexion.read(&mut peticion).unwrap();
                let codigo = if peticion[..leidos].starts_with(b"GET /v1/models ") {
                    "200 OK"
                } else {
                    "404 Not Found"
                };
                write!(
                    conexion,
                    "HTTP/1.1 {codigo}\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{{}}"
                )
                .unwrap();
            }
        });
        let activo = |motor: &str| {
            let spec = serde_json::json!({"puerto": puerto, "motor": motor});
            servicio_activo(spec.as_object().unwrap())
        };
        assert!(activo("uzu"));
        assert!(!activo("llamacpp"));
    }

    #[test]
    fn los_dedicados_en_vuelo_se_cuentan_como_util_en_vuelo_dedicado() {
        use serde_json::json;
        let cuenta = |salud: Value, ident: &str| en_vuelo_dedicado(Some(&salud), ident);
        let salud = json!({"modelo": "otro", "en_vuelo": 1, "dedicados_en_vuelo": {"ded": 2}});
        assert_eq!(cuenta(salud, "ded"), 2);
        assert_eq!(cuenta(json!({"modelo": "otro", "en_vuelo": 1}), "ded"), 0);
        assert_eq!(en_vuelo_dedicado(None, "ded"), 0);
        assert_eq!(cuenta(json!([1]), "ded"), 0);
        for raro in [json!("2"), json!(true), json!(2.0), json!(null), json!([2])] {
            assert_eq!(
                cuenta(json!({"dedicados_en_vuelo": {"ded": raro}}), "ded"),
                0
            );
        }
        assert_eq!(cuenta(json!({"dedicados_en_vuelo": {"ded": -3}}), "ded"), 0);
        assert_eq!(
            cuenta(json!({"dedicados_en_vuelo": {"ded": u64::MAX}}), "ded"),
            i64::MAX
        );
        assert_eq!(cuenta(json!({"dedicados_en_vuelo": [1]}), "ded"), 0);
        // Si es el modelo activo de la instancia, ya lo cuenta su `en_vuelo`.
        assert_eq!(
            cuenta(
                json!({"modelo": "ded", "dedicados_en_vuelo": {"ded": 2}}),
                "ded"
            ),
            0
        );
        let varios =
            json!({"modelo": "b", "dedicados_en_vuelo": {"a": 1, "b": 4, "c": 0, "d": true}});
        assert_eq!(dedicados_en_vuelo(Some(&varios)), vec!["a".to_owned()]);
        assert_eq!(dedicados_en_vuelo(None), Vec::<String>::new());
    }

    #[test]
    fn las_lineas_de_ps_se_parten_como_split_de_python() {
        assert_eq!(
            partir_en_tres("  12  345 /x/llama-server --port  8 "),
            Some(["12", "345", "/x/llama-server --port  8"])
        );
        assert_eq!(partir_en_tres("12 345"), None);
    }

    #[test]
    fn las_ordenes_que_solo_mencionan_un_motor_no_son_servidores() {
        assert!(no_es_servidor("-zsh -c llama-server"));
        assert!(no_es_servidor("/usr/bin/tail -f mlx-serve.log"));
        assert!(no_es_servidor("/opt/bin/Python3.15 -c import x"));
        assert!(!no_es_servidor("/opt/bin/python3.15 -m mlx_lm.server"));
        assert!(!no_es_servidor("/x/llama-server --port 8"));
    }

    #[test]
    fn int_de_un_valor_json_distingue_lo_que_el_original_atrapa() {
        assert!(matches!(
            entero(&serde_json::json!("8790")),
            Entero::Si(8790)
        ));
        assert!(matches!(
            entero(&serde_json::json!(8790.9)),
            Entero::Si(8790)
        ));
        assert!(matches!(entero(&serde_json::json!(true)), Entero::Si(1)));
        assert!(matches!(entero(&serde_json::json!("x")), Entero::Atrapado));
        assert!(matches!(entero(&Value::Null), Entero::Atrapado));
        assert!(matches!(
            entero(&serde_json::json!("1_0")),
            Entero::Original
        ));
    }

    #[test]
    fn el_nombre_legible_pone_en_mayusculas_los_tamanos() {
        assert_eq!(capitalizar("qWEN"), "Qwen");
        assert_eq!(capitalizar(""), "");
        assert!(TAMANO.is_match("0.6b") && TAMANO.is_match("270m") && !TAMANO.is_match("b7"));
    }

    #[test]
    fn el_lsof_con_bytes_no_utf8_anota_los_puertos() {
        // El original sustituye los bytes no UTF-8 de la tabla de `lsof` y sigue anotando puertos.
        let f = Falsos::nuevo();
        f.script(
            "ps",
            b"#!/bin/sh\nprintf '4242 524288 mlx-serve --modelo /modelos/modelo.gguf\\n'\n",
        );
        let lsof = f.script(
            "lsof",
            b"#!/bin/sh\nprintf 'COMMAND   PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\\nsrv\\341  4242  usuario   5u  IPv4  0x123      0t0  TCP 127.0.0.1:8790 (LISTEN)\\n'\n",
        );
        let lsof = lsof.to_string_lossy();
        let opciones = f.opciones(Duration::from_secs(5));
        let lista = servidores_con_lsof(&lsof, &opciones).expect("la tabla de procesos se lee");
        assert_eq!(lista.len(), 1);
        assert_eq!(lista[0].pid, 4242);
        assert_eq!(lista[0].puertos, vec![8790]);
    }

    #[test]
    fn el_lsof_que_no_acaba_devuelve_none() {
        // El original lanza `TimeoutExpired` y `servidores()` se propaga; aquí eso es `None`.
        let f = Falsos::nuevo();
        f.script(
            "ps",
            b"#!/bin/sh\nprintf '4242 524288 mlx-serve --modelo /modelos/modelo.gguf\\n'\n",
        );
        let lsof = f.script("lsof", b"#!/bin/sh\nexec /bin/sleep 10\n");
        let lsof = lsof.to_string_lossy().into_owned();
        let inicio = std::time::Instant::now();
        let resultado = std::thread::scope(|ambito| {
            let opciones = f.opciones(Duration::from_millis(300));
            let (envio, recepcion) = std::sync::mpsc::channel();
            ambito.spawn(move || {
                let _ = envio.send(servidores_con_lsof(&lsof, &opciones));
            });
            recepcion
                .recv_timeout(Duration::from_secs(10))
                .expect("servidores no debe colgarse: el plazo debe mandar")
        });
        assert!(
            inicio.elapsed() < Duration::from_secs(5),
            "el plazo debe vencer pronto"
        );
        assert!(
            resultado.is_none(),
            "un lsof que no acaba deja a `servidores()` sin dato"
        );
    }
}
