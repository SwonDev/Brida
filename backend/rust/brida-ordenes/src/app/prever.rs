//! `modelos-control prever-memoria --json-stdin` (`sondas.prever_memoria`): la guardia de memoria
//! de `mcode-servidor --prever` evaluada para varios contextos, más lo que impediría cargar aunque
//! la memoria alcance (un bloqueo del motor) y si el modelo ya está cargado. Aquí no se estima
//! nada: la previsión la hace `mcode-servidor` con las funciones de una carga real.

use std::process::{Command, ExitCode};
use std::sync::LazyLock;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::tabla_procesos::{OpcionesPs, salida_ps};
use brida_nucleo::{RutasBrida, json_py, memoria};
use regex::Regex;
use serde_json::{Map, Value};

use super::sondas;
use super::{Respuesta, arrancar, cabecera, error, responder};
use crate::harness::proceso::corre;
use crate::modelos_control::estado::motores_bloqueados;

/// Contextos que admite una previsión, como mucho.
const MAX_CONTEXTOS: usize = 8;
/// El contexto más grande que admite (2^21 tokens).
const MAX_CONTEXTO: i64 = 1 << 21;
/// Plazo de `mcode-servidor --prever`.
const PLAZO_PREVER: Duration = Duration::from_secs(60);
/// Memoria cableada con la que megakernel aún arranca (`lanzador_megakernel.MAX_WIRED_PREVIO_GIB`).
const MAX_WIRED_PREVIO_GIB: f64 = 12.0;
/// Claves que la respuesta pone siempre: si la guardia ya trae una, el original lanza al juntarlas.
const CLAVES_PROPIAS: &[&str] = &["estado", "fuente", "cargado", "arranque_bloqueado", "nota"];

/// Los servidores de modelos que reconoce el lanzador de megakernel (`_SERVIDOR`).
static SERVIDOR_MEGAKERNEL: LazyLock<Regex> = LazyLock::new(|| {
    compilar(
        r"(llama-server|omlx-server|omlx serve|mlx_lm\.server|mlx_vlm\.server|mlx-server-wrapper|mlx-serve|qwg serve|strata serve|mtplx serve|mtplx\.server|sd-server|adaptador_ollama\.py|adaptador_nanoattention\.py|nano session|ollama serve|mkserve)",
    )
});
static PAGINA: LazyLock<Regex> = LazyLock::new(|| compilar(r"page size of (\d+)"));
static CABLEADAS: LazyLock<Regex> = LazyLock::new(|| compilar(r"Pages wired down:\s+(\d+)"));
/// Programas cuya línea de órdenes puede citar un servidor sin serlo (`_NO_SERVIDOR`).
const NO_SERVIDOR: &[&str] = &[
    "grep", "pgrep", "pkill", "rg", "tg", "ps", "bash", "zsh", "sh", "log", "timeout", "nice",
];

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|e| unreachable!("patrón fijo inválido: {e}"))
}

/// Responde `prever-memoria --json-stdin` o declina (`None`). Otra forma la rechaza el despacho
/// del original con su error genérico; se le deja a él.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json-stdin".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = prever(&rutas);
    responder(&rutas, respuesta)
}

/// Lo que responde la guardia: su objeto, o la respuesta de error si no responde un JSON.
type Guardia = Result<Map<String, Value>, Map<String, Value>>;

/// Lo que se le pide a la guardia.
struct Pedido {
    ident: String,
    motor: Option<String>,
    /// Los contextos ya escritos como los escribe `str()`.
    contextos: Option<Vec<String>>,
}

fn prever(rutas: &RutasBrida) -> Respuesta {
    let entrada = match sondas::leer_entrada() {
        Ok(entrada) => entrada,
        Err(respuesta) => return respuesta,
    };
    let pedido = match validar(&entrada) {
        Ok(pedido) => pedido,
        Err(mensaje) => return Ok(error("entrada", mensaje, None)),
    };
    let mut datos = match guardia(rutas, &pedido)? {
        Ok(datos) => datos,
        Err(respuesta) => return Ok(respuesta),
    };
    if json_py::verdadero(datos.get("error")) {
        let motivo = datos.get("error").cloned().unwrap_or(Value::Null);
        return Ok(cabecera("error", motivo));
    }
    datos.shift_remove("error");
    let ya = sondas::cargado(rutas, &pedido.ident)?.is_some();
    let (bloqueado, motivo) = arranque_bloqueado(rutas, datos.get("motor"))?;
    marcar_evaluaciones(&mut datos, |cabe| cabe && !bloqueado)?;
    if CLAVES_PROPIAS.iter().any(|c| datos.contains_key(*c)) {
        return Err(Fallo::excepcion());
    }
    let mut respuesta = cabecera("ok", Value::Null);
    // Una `version_contrato` de la guardia sustituye a la propia en su sitio, como en el dict.
    respuesta.extend(datos);
    let mut bloqueo = Map::new();
    bloqueo.insert("bloqueado".to_owned(), Value::Bool(bloqueado));
    bloqueo.insert("motivo".to_owned(), motivo);
    let nota =
        ya.then(|| "el modelo ya está cargado: su memoria ya cuenta en wired_gib".to_owned());
    respuesta.insert("fuente".to_owned(), Value::from("motivo_no_cabe"));
    respuesta.insert("cargado".to_owned(), Value::Bool(ya));
    respuesta.insert("arranque_bloqueado".to_owned(), Value::Object(bloqueo));
    respuesta.insert("nota".to_owned(), nota.map_or(Value::Null, Value::from));
    Ok(respuesta)
}

/// `_ident`, `_motor` y la comprobación de `contextos`, en ese orden.
fn validar(entrada: &Map<String, Value>) -> Result<Pedido, &'static str> {
    let ident = sondas::ident(entrada)?;
    let motor = sondas::motor(entrada)?;
    let contextos = match entrada.get("contextos") {
        None | Some(Value::Null) => None,
        Some(valor) => Some(
            contextos(valor)
                .ok_or("«contextos» debe ser una lista de 1 a 8 enteros entre 1 y 2097152")?,
        ),
    };
    Ok(Pedido {
        ident,
        motor,
        contextos,
    })
}

/// Los contextos como texto si son de 1 a 8 enteros válidos. En Python `True` es el entero 1, y
/// `str(True)` lo escribe con su nombre.
fn contextos(valor: &Value) -> Option<Vec<String>> {
    let lista = valor.as_array()?;
    if lista.is_empty() || lista.len() > MAX_CONTEXTOS {
        return None;
    }
    lista
        .iter()
        .map(|c| match c {
            Value::Bool(true) => Some("True".to_owned()),
            Value::Number(n) => n
                .as_i64()
                .filter(|x| (1..=MAX_CONTEXTO).contains(x))
                .map(|x| x.to_string()),
            _ => None,
        })
        .collect()
}

/// `mcode-servidor --prever`: `Ok(Ok(datos))` con el objeto que responde, `Ok(Err(respuesta))` si
/// no responde un JSON.
fn guardia(rutas: &RutasBrida, pedido: &Pedido) -> Result<Guardia, Fallo> {
    let mut orden = Command::new(orden_propia(rutas, "mcode-servidor"));
    orden.args(["--prever", &pedido.ident]);
    if let Some(motor) = &pedido.motor {
        orden.args(["--motor", motor]);
    }
    if let Some(contextos) = &pedido.contextos {
        orden.args(["--contextos", &contextos.join(",")]);
    }
    // Ni lanzarlo ni el plazo los recoge el original: son el error genérico.
    let terminado = corre(orden, PLAZO_PREVER).map_err(|_| Fallo::excepcion())?;
    // Una salida que no es UTF-8 lanza al decodificarla; la resuelve el original.
    if terminado.stdout.contains('\u{fffd}') || terminado.stderr.contains('\u{fffd}') {
        return Err(Fallo::Original);
    }
    match json_py::cargar(&terminado.stdout)? {
        Some(Value::Object(datos)) => Ok(Ok(datos)),
        Some(_) => Err(Fallo::excepcion()),
        None => Ok(Err(error(
            "guardia",
            "la guardia de memoria no respondió",
            None,
        ))),
    }
}

/// `arranque_bloqueado(motor)`: un bloqueo del registro o, con megakernel, su guarda propia (nada
/// más cargado y poca memoria cableada). `(bloqueado, motivo)`.
fn arranque_bloqueado(rutas: &RutasBrida, motor: Option<&Value>) -> Result<(bool, Value), Fallo> {
    let bloqueados = motores_bloqueados(rutas).ok_or(Fallo::Original)?;
    let clave = match motor {
        _ if !json_py::verdadero(motor) => Some(""),
        Some(Value::String(s)) => Some(s.as_str()),
        // Una lista o un objeto no se pueden buscar en un dict.
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        // Un número no coincide con ninguna clave de texto.
        _ => None,
    };
    if let Some(motivo) = clave
        .and_then(|c| bloqueados.get(c))
        .filter(|m| json_py::verdadero(Some(m)))
    {
        return Ok((true, motivo.clone()));
    }
    if clave == Some("megakernel") {
        let otros = otros_servidores()?;
        if let Some(primero) = otros.first() {
            let motivo = format!(
                "megakernel solo arranca con nada cargado y hay {} servidores de modelos vivos ({primero})",
                otros.len()
            );
            return Ok((true, Value::from(motivo)));
        }
        if wired_gib().is_none_or(|w| w > MAX_WIRED_PREVIO_GIB) {
            let motivo = "megakernel solo arranca con ≤ 12 GB de memoria cableada";
            return Ok((true, Value::from(motivo)));
        }
    }
    Ok((false, Value::Null))
}

/// `lanzador_megakernel.otros_servidores()`: `pid N: servidor` de cada servidor de modelos vivo.
fn otros_servidores() -> Result<Vec<String>, Fallo> {
    let tabla = salida_ps(&["ps", "-axo", "pid=,command="], &OpcionesPs::default())
        .map_err(|_| Fallo::Original)?;
    let propio = i64::from(std::process::id());
    let mut lista = Vec::new();
    for linea in tabla.lines() {
        let Some((pid, orden)) = linea.trim().split_once(char::is_whitespace) else {
            continue;
        };
        let orden = orden.trim_start();
        // Un PID que `int()` no lee es un `ValueError` que el despacho traduce a su manera.
        let numero: i64 = pid.parse().map_err(|_| Fallo::Original)?;
        if numero == propio {
            continue;
        }
        let programa = orden.split_whitespace().next().unwrap_or_default();
        let base = programa.rsplit('/').next().unwrap_or(programa);
        if NO_SERVIDOR.contains(&base) || orden.contains("modelos-control") {
            continue;
        }
        if let Some(servidor) = SERVIDOR_MEGAKERNEL.find(orden) {
            lista.push(format!("pid {pid}: {}", servidor.as_str()));
        }
    }
    Ok(lista)
}

/// `lanzador_megakernel._wired_gib()`: la memoria cableada según `vm_stat`, o `None` si no se lee.
fn wired_gib() -> Option<f64> {
    let salida = corre(Command::new("vm_stat"), Duration::from_secs(10)).ok()?;
    if salida.stdout.contains('\u{fffd}') || salida.stderr.contains('\u{fffd}') {
        return None;
    }
    let numero = |patron: &Regex| -> Option<Option<i64>> {
        let cifras = patron.captures(&salida.stdout)?.get(1)?.as_str();
        // Unas cifras ASCII que no caben en 64 bits son, para Python, un wired enorme (`Some(None)`).
        match cifras.parse() {
            Ok(n) => Some(Some(n)),
            Err(_) if cifras.bytes().all(|b| b.is_ascii_digit()) => Some(None),
            Err(_) => None,
        }
    };
    let (paginas, pagina) = (numero(&CABLEADAS)?, numero(&PAGINA)?);
    let bytes = match (paginas, pagina) {
        (Some(0), _) | (_, Some(0)) => Some(0),
        (Some(a), Some(b)) => a.checked_mul(b),
        _ => None,
    };
    Some(
        bytes
            .and_then(memoria::exacto)
            .map_or(f64::INFINITY, |b| b / 1_073_741_824.0),
    )
}

/// `e["puede_cargar"] = bool(e.get("cabe_ahora")) and not bloqueado` en cada evaluación: `puede`
/// recibe `cabe_ahora`.
fn marcar_evaluaciones(
    datos: &mut Map<String, Value>,
    puede: impl Fn(bool) -> bool,
) -> Result<(), Fallo> {
    let Some(evaluaciones) = datos
        .get_mut("evaluaciones")
        .filter(|e| json_py::verdadero(Some(e)))
    else {
        return Ok(());
    };
    let Value::Array(lista) = evaluaciones else {
        return Err(Fallo::excepcion());
    };
    for evaluacion in lista {
        let Value::Object(e) = evaluacion else {
            return Err(Fallo::excepcion());
        };
        let cabe = json_py::verdadero(e.get("cabe_ahora"));
        e.insert("puede_cargar".to_owned(), Value::Bool(puede(cabe)));
    }
    Ok(())
}
