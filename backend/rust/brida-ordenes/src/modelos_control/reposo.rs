//! `modelos-control reposo [min]`: apaga los servidores propios que llevan `min` minutos sin uso
//! (30 por defecto) y, con la misma regla, los servicios de imagen.
//!
//! Un servidor sigue encendido si está ocupado, si el usuario pidió mantenerlo, si algún proceso
//! vivo lo usa (el registro de `mcode-servidor` en `uso/<id>.json`) o si su registro se escribió
//! hace menos que su plazo (el de `retencion.json` o los minutos de la orden). Todo lo que el
//! original podría leer de otra forma (`retencion.json`, los registros de uso o los plist de
//! launchd) se comprueba antes de apagar nada; si algo no encaja, la orden la responde él.

use std::io::{Read as _, Seek as _, SeekFrom, Write as _};
use std::path::Path;
use std::time::SystemTime;

use brida_nucleo::{Cerrojo, RutasBrida, json_py};
use serde_json::{Map, Value};

use super::carga::{Barra, Parada, Resultado, imagen_activa, launchctl, parar_servicio};
use super::retencion::{es_el_mismo, leer as leer_retencion, ttl_valido};
use super::servidores::{
    en_vuelo_dedicado, instancias, modelos_imagen, ocupado, propio, salud_o_tarda, servicio,
    servicio_activo,
};

/// Los minutos de `reposo` sin argumento.
pub(super) const MINUTOS_DEFECTO: f64 = 30.0;

/// `float(texto)` para los minutos, si el resultado no es negativo. Lo que `float()` rechaza (el
/// error de uso), lo que acepta y Rust no (espacios, `1_0`) y los negativos los responde el
/// original. `NaN` pasa, como en él: ningún plazo se cumple.
pub(super) fn minutos(texto: &str) -> Option<f64> {
    let valor: f64 = texto.parse().ok()?;
    (valor.is_nan() || valor >= 0.0).then_some(valor)
}

/// Lo que el original lee al decidir, comprobado antes de apagar nada. `None` si alguna lectura
/// no la haría igual (y la orden la responde él).
pub(super) fn comprobar(barra: &Barra) -> Option<()> {
    let retencion = leer_retencion(&barra.rutas)?;
    for (ident, spec) in &barra.catalogo {
        let ficha = retencion.get(ident);
        if json_py::verdadero(ficha) && !ficha.is_some_and(Value::is_object) {
            return None;
        }
        let Some(spec) = spec.as_object() else {
            continue;
        };
        if ident.contains('\0') || !propio(spec) {
            continue;
        }
        leer_uso(&ruta_uso(&barra.rutas, ident))?;
        if let Registro::Original = registro_de(&barra.rutas, servicio(spec)) {
            return None;
        }
    }
    let imagen = modelos_imagen(&barra.rutas).unwrap_or_default();
    // `imagen.descargar` compone la etiqueta con lo que haya en `servicio`.
    let servicio_raro = |m: &Value| m.get("servicio").is_some_and(|s| !s.is_string());
    (!imagen.values().any(servicio_raro)).then_some(())
}

/// `reposo(minutos)` y después `imagen.reposo(minutos)`, cuyos fallos se tragan.
pub(super) fn reposo(barra: &Barra, minutos: f64) -> Resultado {
    let retencion = leer_retencion(&barra.rutas).unwrap_or_default();
    for (ident, spec) in &barra.catalogo {
        let Some(spec) = spec.as_object() else {
            continue;
        };
        if !propio(spec) || !servicio_activo(spec) || ocupado(spec) {
            continue;
        }
        let ficha = retencion.get(ident).and_then(Value::as_object);
        if ficha.is_some_and(|f| f.get("mantener") == Some(&Value::Bool(true))) {
            continue;
        }
        let limite = ficha
            .and_then(ttl_valido)
            .map_or(minutos, |ttl| f64::from(ttl) / 60.0);
        if !sesiones_abiertas(&ruta_uso(&barra.rutas, ident)).is_empty()
            || dedicado_en_vuelo(&barra.rutas, ident)
        {
            continue;
        }
        let quieto = match registro_de(&barra.rutas, servicio(spec)) {
            Registro::Ruta(log) => match segundos_quieto(Path::new(&log)) {
                Some(segundos) => segundos,
                None => continue,
            },
            Registro::Ninguno | Registro::Original => 0.0,
        };
        if quieto >= limite * 60.0 {
            parar_servicio(barra, spec, Parada::Automatica)?;
        }
    }
    reposo_imagen(barra, minutos);
    Ok(())
}

/// `dedicado_en_vuelo(ident)`: si alguna instancia tiene un chat en curso hacia `ident` por su servidor dedicado, o si
/// alguna no contesta a tiempo y puede tenerlo. Sin registro de instancias legible no hay gestor que pueda tenerlo.
fn dedicado_en_vuelo(rutas: &RutasBrida, ident: &str) -> bool {
    instancias(rutas)
        .unwrap_or_default()
        .iter()
        .any(|i| salud_o_tarda(i.puerto).map_or(true, |h| en_vuelo_dedicado(h.as_ref(), ident) > 0))
}

/// `imagen.reposo(minutos)`: apaga los servicios de imagen encendidos cuyo registro lleva
/// `minutos` sin escribirse. Donde el original lanzaría, deja de recorrer.
fn reposo_imagen(barra: &Barra, minutos: f64) {
    let Some(modelos) = modelos_imagen(&barra.rutas) else {
        return;
    };
    for (ident, m) in &modelos {
        if !m.is_object() || ident.contains('\0') {
            return;
        }
        match imagen_activa(m) {
            Some(true) => {}
            Some(false) => continue,
            None => return,
        }
        let log = format!("{}/imagen-{ident}.log", barra.rutas.logs_servicios());
        let Some(quieto) = segundos_quieto(Path::new(&log)) else {
            continue;
        };
        if quieto >= minutos * 60.0 {
            let Some(etiqueta) = m.get("servicio").and_then(Value::as_str) else {
                return;
            };
            let destino = format!("gui/{}/{etiqueta}", barra.uid);
            if launchctl(&["kill", "TERM", &destino]).is_err() {
                return;
            }
        }
    }
}

/// El registro de uso de un modelo, que escribe `mcode-servidor`.
fn ruta_uso(rutas: &RutasBrida, ident: &str) -> String {
    format!("{}/.config/modelos-locales/uso/{ident}.json", rutas.home())
}

/// Una entrada de un registro de uso: su clave, su valor y el PID que da `int(clave)`.
struct Entrada {
    clave: String,
    valor: Value,
    pid: i32,
}

/// Un registro de uso leído: las entradas con PID y cuántas claves tenía el objeto (si alguna se
/// descarta, el original lo reescribe).
struct Uso {
    entradas: Vec<Entrada>,
    claves: usize,
}

/// Las entradas de un registro de uso, como las vería `sesiones_abiertas` sin tocar el archivo.
/// `None` si el original lo leería de otra forma o lanzaría (y la orden la responde él).
fn leer_uso(ruta: &str) -> Option<Uso> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Some(Uso::vacio());
    };
    interpretar_uso(&bytes)
}

impl Uso {
    fn vacio() -> Self {
        Self {
            entradas: Vec::new(),
            claves: 0,
        }
    }
}

/// El contenido de un registro de uso, con las entradas cuya clave `int()` rechazaría ya
/// descartadas (el original no las cuenta). Un texto vacío o que no es JSON es un registro vacío.
fn interpretar_uso(bytes: &[u8]) -> Option<Uso> {
    let texto = std::str::from_utf8(bytes).ok()?;
    if texto.trim().is_empty() || texto.starts_with('\u{feff}') {
        return Some(Uso::vacio());
    }
    let datos: Value = serde_json::from_str(texto).ok()?;
    json_py::fiel(&datos).then_some(())?;
    let Value::Object(datos) = datos else {
        return None;
    };
    let claves = datos.len();
    let mut entradas = Vec::new();
    for (clave, valor) in datos {
        if let Clave::Pid(pid) = pid_de_clave(&clave)? {
            entradas.push(Entrada { clave, valor, pid });
        }
    }
    Some(Uso { entradas, claves })
}

/// Lo que `int(clave)` da para el PID de una entrada.
#[derive(Debug, PartialEq, Eq)]
enum Clave {
    /// Cifras ASCII que caben en un `pid_t`.
    Pid(i32),
    /// `int()` la rechazaría sin duda: el original la descarta.
    Descartada,
}

/// `int(clave)` para un PID; `None` si `int()` la aceptaría de otra forma (`1_0`, cifras de otras
/// escrituras) o `os.kill` lanzaría con ella (no cabe en un `pid_t`).
fn pid_de_clave(clave: &str) -> Option<Clave> {
    let limpio = clave.trim();
    let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
    if !cifras.is_empty() && cifras.bytes().all(|b| b.is_ascii_digit()) {
        return limpio.parse::<i32>().ok().map(Clave::Pid);
    }
    let dudosa = clave.chars().any(|c| c.is_numeric() || c == '_');
    (!dudosa).then_some(Clave::Descartada)
}

/// `sesiones_abiertas(ident)`: los procesos vivos que usan el modelo. Bajo el cerrojo del propio
/// registro (que se crea si falta), quita los muertos y reescribe el archivo si cambió.
fn sesiones_abiertas(ruta: &str) -> Vec<i32> {
    let Ok(cerrojo) = Cerrojo::tomar(Path::new(ruta)) else {
        return Vec::new();
    };
    let Some(mut archivo) = cerrojo.archivo() else {
        return Vec::new();
    };
    let mut bytes = Vec::new();
    if archivo.read_to_end(&mut bytes).is_err() {
        return Vec::new();
    }
    // Lo que no es JSON se lee como vacío; lo demás ya lo comprobó `comprobar`.
    let Some(Uso { entradas, claves }) = interpretar_uso(&bytes) else {
        return Vec::new();
    };
    let mut vivos = Map::new();
    let mut pids = Vec::new();
    for Entrada { clave, valor, pid } in entradas {
        // SAFETY: la señal 0 no envía nada: solo comprueba que el proceso existe.
        if unsafe { libc::kill(pid, 0) } == 0 && es_el_mismo(pid.into(), &valor) {
            vivos.insert(clave, valor);
            pids.push(pid);
        }
    }
    if vivos.len() != claves {
        let texto = json_py::volcar(&Value::Object(vivos));
        let reescrito = archivo
            .seek(SeekFrom::Start(0))
            .and_then(|_| archivo.set_len(0))
            .and_then(|()| archivo.write_all(texto.as_bytes()));
        if reescrito.is_err() {
            return Vec::new();
        }
    }
    pids
}

/// Lo que `log_de(servicio)` devuelve: la ruta del registro del plist de launchd, nada, o algo que
/// solo el original sabría usar.
enum Registro {
    Ruta(String),
    Ninguno,
    Original,
}

/// `log_de(servicio)`: `StandardOutPath` del plist del servicio en `~/Library/LaunchAgents`.
fn registro_de(rutas: &RutasBrida, etiqueta: &str) -> Registro {
    let ruta = format!("{}/Library/LaunchAgents/{etiqueta}.plist", rutas.home());
    let Ok(plist::Value::Dictionary(datos)) = plist::Value::from_file(ruta) else {
        return Registro::Ninguno;
    };
    match datos.get("StandardOutPath") {
        None => Registro::Ninguno,
        Some(plist::Value::String(log)) if log.is_empty() => Registro::Ninguno,
        Some(plist::Value::String(log)) if !log.contains('\0') => Registro::Ruta(log.clone()),
        Some(_) => Registro::Original,
    }
}

/// Segundos desde la última escritura de `ruta` (`time.time() - os.path.getmtime(ruta)`); `None`
/// si no se puede consultar.
fn segundos_quieto(ruta: &Path) -> Option<f64> {
    let escrito = std::fs::metadata(ruta).ok()?.modified().ok()?;
    let ahora = SystemTime::now();
    Some(match ahora.duration_since(escrito) {
        Ok(pasado) => pasado.as_secs_f64(),
        Err(futuro) => -futuro.duration().as_secs_f64(),
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_minutos_se_leen_como_float_o_los_responde_el_original() {
        assert_eq!(minutos("5"), Some(5.0));
        assert_eq!(minutos("1e1"), Some(10.0));
        assert!(minutos("nan").is_some_and(f64::is_nan));
        assert_eq!(minutos("-1"), None, "negativo: error de uso");
        assert_eq!(minutos(" 5"), None, "float() lo acepta, Rust no");
        assert_eq!(minutos("1_0"), None);
        assert_eq!(minutos("x"), None);
    }

    #[test]
    fn las_claves_de_uso_siguen_a_int() {
        assert_eq!(pid_de_clave("123"), Some(Clave::Pid(123)));
        assert_eq!(pid_de_clave(" -4 "), Some(Clave::Pid(-4)));
        assert_eq!(
            pid_de_clave("abc"),
            Some(Clave::Descartada),
            "ValueError: se descarta"
        );
        assert_eq!(pid_de_clave("1_0"), None, "int() la acepta");
        assert_eq!(pid_de_clave("٣"), None, "cifras de otra escritura");
        assert_eq!(pid_de_clave("99999999999"), None, "os.kill lanzaría");
    }

    #[test]
    fn un_registro_de_uso_que_solo_python_lee_lo_responde_el_original() {
        assert_eq!(interpretar_uso(b"").map(|u| u.entradas.len()), Some(0));
        assert_eq!(
            interpretar_uso(b"no es json").map(|u| u.entradas.len()),
            None
        );
        assert_eq!(interpretar_uso(b"[1]").map(|u| u.entradas.len()), None);
        assert_eq!(
            interpretar_uso(b"{\"1\": 1, \"x\": 2}").map(|u| u.entradas.len()),
            Some(1)
        );
        assert_eq!(
            interpretar_uso(b"{\"1\": 1e400}").map(|u| u.entradas.len()),
            None
        );
    }

    #[test]
    fn el_plazo_de_retencion_solo_vale_entero_y_en_rango() {
        let ficha = |v: Value| serde_json::json!({ "ttl_s": v }).as_object().cloned();
        let ttl = |v: Value| ficha(v).as_ref().and_then(ttl_valido);
        assert_eq!(ttl(serde_json::json!(60)), Some(60));
        assert_eq!(ttl(serde_json::json!(60.0)), None);
        assert_eq!(ttl(serde_json::json!(29)), None);
        assert_eq!(ttl(serde_json::json!(true)), None);
    }

    #[test]
    fn el_tiempo_quieto_de_un_archivo_que_falta_no_se_conoce() {
        assert!(segundos_quieto(Path::new("/no/existe/registro.log")).is_none());
    }
}
