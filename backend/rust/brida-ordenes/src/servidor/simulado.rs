//! `mcode-servidor --motor-simulado --puerto <p>`: el motor de prueba que responde a todo `GET` con
//! su `/health` en JSON, sin cargar ningún modelo. Solo arranca con `GESTOR_PRUEBA` y en el bloque de
//! puertos de la suite (`puertos_prueba.rango()`).
//!
//! El servidor repite el `BaseHTTPRequestHandler` de Python con `HTTP/1.0` ([`http`]): una petición
//! por conexión, `501` para cualquier método que no sea `GET` y los mismos errores de análisis.
//!
//! Antes de cualquier efecto deriva todo lo que en el original lanzaría: un puerto que `int()` no lee
//! o que no se puede enlazar, unos bloques de puertos mal configurados y una variable de entorno que
//! no es UTF-8 o un entero que no cabe en 64 bits.

use std::io::Write as _;
use std::net::TcpListener;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Arc;

use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value};

use super::http::{self, Protocolo};
use super::importar;

/// `TAMANO` de `puertos_prueba`: puertos de cada bloque.
const TAMANO_BLOQUE: i64 = 10;

/// Responde `--motor-simulado` (o deriva con `None`) y crea la carpeta de la instancia como el
/// original al importarse.
pub(super) fn ejecutar(
    argumentos: &[String],
    rutas: &RutasBrida,
    (instancia, carpeta): (&str, &Path),
    ayuda: &str,
) -> Option<ExitCode> {
    importar::ajustes_validos(rutas, instancia)?;
    importar::catalogo_del_servidor(rutas, &crate::casa::home()?)?;
    let Some(i) = argumentos.iter().position(|a| a == "--puerto") else {
        let _ = std::fs::create_dir_all(carpeta);
        let _ = writeln!(
            std::io::stderr().lock(),
            "mcode-servidor: --motor-simulado necesita --puerto"
        );
        let _ = writeln!(std::io::stdout().lock(), "{ayuda}");
        return Some(ExitCode::from(2));
    };
    let Entero::Valor(puerto) = int_py(argumentos.get(i + 1)?) else {
        return None;
    };
    if std::env::var_os("GESTOR_PRUEBA").is_none_or(|v| v.is_empty()) {
        return Some(rechazo(
            carpeta,
            "mcode-servidor: motor simulado solo permitido en pruebas aisladas",
        ));
    }
    let (desde, hasta) = rango_prueba()?;
    let Some(puerto) = u16::try_from(puerto)
        .ok()
        .filter(|p| (desde..hasta).contains(&i64::from(*p)))
    else {
        let aviso = format!("las pruebas usan los puertos {desde}-{}", hasta - 1);
        return Some(rechazo(carpeta, &aviso));
    };
    let cuerpo = cuerpo_health()?;
    let oyente = TcpListener::bind(("127.0.0.1", puerto)).ok()?;
    let _ = std::fs::create_dir_all(carpeta);
    Some(servir(oyente, cuerpo.into_bytes().into()))
}

/// Crea la carpeta, escribe el aviso en stderr y sale con 2.
fn rechazo(carpeta: &Path, aviso: &str) -> ExitCode {
    let _ = std::fs::create_dir_all(carpeta);
    let _ = writeln!(std::io::stderr().lock(), "{aviso}");
    ExitCode::from(2)
}

/// Lo que da `int(texto)` en Python.
pub(super) enum Entero {
    Valor(i64),
    /// `int()` lanzaría `ValueError`.
    Invalido,
    /// Lo que solo el original lee igual: dígitos o espacios no ASCII, o un entero de más de 64 bits.
    Deriva,
}

/// Los espacios ASCII que `str.strip()` y `str.split()` de Python quitan.
pub(super) fn espacio_ascii(c: char) -> bool {
    matches!(c, ' ' | '\t'..='\r' | '\x1c'..='\x1f')
}

/// `int(texto)` en base 10: espacios alrededor, signo y guiones bajos sueltos entre cifras. A
/// diferencia de `str.strip()`, `int()` no quita los separadores `\x1c`–`\x1f`.
pub(super) fn int_py(texto: &str) -> Entero {
    if !texto.is_ascii() {
        return Entero::Deriva;
    }
    let limpio = texto.trim_matches([' ', '\t', '\n', '\x0b', '\x0c', '\r']);
    let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio).as_bytes();
    let bien = cifras.first().is_some_and(u8::is_ascii_digit)
        && cifras.last().is_some_and(u8::is_ascii_digit)
        && cifras.iter().all(|b| b.is_ascii_digit() || *b == b'_')
        && !cifras.windows(2).any(|par| par == b"__");
    if !bien {
        return Entero::Invalido;
    }
    limpio
        .replace('_', "")
        .parse()
        .map_or(Entero::Deriva, Entero::Valor)
}

/// Una variable de entorno como texto: `Ok(None)` si falta y `Err` si no es UTF-8.
fn variable(nombre: &str) -> Result<Option<String>, ()> {
    match std::env::var(nombre) {
        Ok(valor) => Ok(Some(valor)),
        Err(std::env::VarError::NotPresent) => Ok(None),
        Err(std::env::VarError::NotUnicode(_)) => Err(()),
    }
}

/// `int(os.environ.get(nombre) or defecto)` con `defecto` si lanza. `None` si deriva.
fn entero_entorno(nombre: &str, defecto: i64) -> Option<i64> {
    match variable(nombre).ok()?.filter(|v| !v.is_empty()) {
        None => Some(defecto),
        Some(texto) => match int_py(&texto) {
            Entero::Valor(n) => Some(n),
            Entero::Invalido => Some(defecto),
            Entero::Deriva => None,
        },
    }
}

/// `puertos_prueba.rango()` como `[desde, hasta)`. `None` donde `_leer_configuracion` lanzaría.
pub(super) fn rango_prueba() -> Option<(i64, i64)> {
    // `int(crudo.strip())` si no queda vacío; los bloques, `int(valor or 3)`.
    let base = match variable("GESTOR_PUERTOS_PRUEBA_BASE").ok()? {
        Some(t) if !t.trim_matches(espacio_ascii).is_empty() => {
            int_py(t.trim_matches(espacio_ascii))
        }
        _ => Entero::Valor(8890),
    };
    let bloques = match variable("GESTOR_PUERTOS_PRUEBA_BLOQUES").ok()? {
        Some(t) if !t.is_empty() => int_py(&t),
        _ => Entero::Valor(3),
    };
    let (Entero::Valor(base), Entero::Valor(bloques)) = (base, bloques) else {
        return None;
    };
    let ultimo = bloques
        .checked_mul(TAMANO_BLOQUE)
        .and_then(|n| n.checked_add(base - 1))?;
    let bien = (1024..=65535).contains(&base)
        && base % TAMANO_BLOQUE == 0
        && bloques >= 1
        && ultimo <= 65535;
    bien.then(|| (base, (base + TAMANO_BLOQUE).min(65536)))
}

/// El cuerpo de `/health`: `json.dumps(cuerpo_datos)` con `ensure_ascii`. `None` si deriva.
fn cuerpo_health() -> Option<String> {
    let en_vuelo = match variable("GESTOR_SIMULADO_EN_VUELO")
        .ok()?
        .filter(|v| !v.is_empty())
    {
        None => 0,
        Some(texto) => match int_py(&texto) {
            Entero::Valor(n) => n.max(0),
            Entero::Invalido => 0,
            Entero::Deriva => return None,
        },
    };
    let mut datos = Map::new();
    datos.insert("estado".into(), "ok".into());
    datos.insert("motor".into(), "simulado".into());
    datos.insert("modelo".into(), "simulado".into());
    datos.insert("en_vuelo".into(), en_vuelo.into());
    let version = variable("GESTOR_SIMULADO_VERSION").ok()?;
    let version = version
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "1.0.0".into());
    datos.insert("version".into(), version.into());
    let paralelismo = entero_entorno("GESTOR_SIMULADO_PARALELISMO", 1)?;
    datos.insert("paralelismo".into(), paralelismo.into());
    datos.insert(
        "ttl_s".into(),
        entero_entorno("GESTOR_SIMULADO_TTL", 300)?.into(),
    );
    let contexto = entero_entorno("GESTOR_SIMULADO_CONTEXTO", 0)?;
    if contexto > 0 {
        datos.insert("contexto".into(), contexto.into());
    }
    if let Some(aviso) = variable("GESTOR_SIMULADO_CONTEXTO_AVISO")
        .ok()?
        .filter(|v| !v.is_empty())
    {
        datos.insert("contexto_aviso".into(), aviso.into());
    }
    Some(json_py::a_ascii(&json_py::volcar(&Value::Object(datos))))
}

/// `serve_forever` hasta el `SIGTERM`: cada conexión es una petición `HTTP/1.0` y todo `GET`
/// responde el mismo cuerpo.
fn servir(oyente: TcpListener, cuerpo: Arc<[u8]>) -> ExitCode {
    http::escuchar(oyente, move |flujo| {
        http::conexion(flujo, Protocolo::Http10, &["GET"], &|_, _, respuesta| {
            respuesta.json(200, &cuerpo);
            Ok(())
        });
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn valor(texto: &str) -> Option<i64> {
        match int_py(texto) {
            Entero::Valor(n) => Some(n),
            _ => None,
        }
    }

    #[test]
    fn int_py_lee_como_python() {
        assert_eq!(valor(" +8_890\n"), Some(8890));
        assert_eq!(valor("-007"), Some(-7));
        for malo in [
            "", "1__0", "_1", "1_", "0x10", "1.0", "- 1", "1\0", "8891\x1f", "\x1c1",
        ] {
            assert!(matches!(int_py(malo), Entero::Invalido), "{malo:?}");
        }
        assert!(matches!(int_py("٣"), Entero::Deriva));
        assert!(matches!(int_py("99999999999999999999"), Entero::Deriva));
    }
}
