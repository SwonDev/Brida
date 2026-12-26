//! `gentle-shell-config`: los modelos de Brida en Gentle Shell, antes el Python
//! `backend/bin/gentle-shell-config`. Idempotente: escribe encima de lo que eliges desde la TUI
//! sin pisarlo, y solo registra lo que cambia.
//!
//! El ejecutable entero se resuelve aquí; los estados que `serde_json` no lee igual que
//! `json.load` (JSON roto o con `NaN`) y los archivos que el original deja con traza se declinan
//! al original, que responde con su propio error.

mod models;
mod settings;

use std::ffi::OsString;
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::Entorno;
use brida_nucleo::argumentos::{Revision, revisar};
use brida_nucleo::json_py;
use serde_json::{Map, Value};

use crate::FilaDerivable;
use crate::harness_config::{Lectura, lee_json};

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[("gentle-shell-config", None, ejecutar)];

/// Opciones con efecto (el conjunto que el `main` original pasa a `revisar`).
const CONOCIDAS: &[&str] = &["--ver"];

/// El docstring del original: `--help` lo imprime byte a byte (y `print` añade su salto).
const AYUDA: &str = "Pone los modelos de Brida en Gentle Shell. Idempotente.

Gentle Shell guarda lo suyo en ~/.gentle-shell/agent, que crea él la primera vez que se abre:
hasta entonces no se hace nada. Lo que la persona elige dentro del programa se respeta.

  · models.json → el proveedor `local`, con los modelos instalados que sirve su gestor
    (mcode-servidor --instancia gentle-shell). Los demás proveedores no se tocan.
  · settings.json → el modelo de arranque si no hay ninguno, el razonamiento de fábrica de
    cada modelo local y cuánto contexto se reserva para resumir.

Uso: gentle-shell-config [--ver]
";

/// Las rutas que usa este ejecutable bajo el HOME, tal cual las constantes del original.
pub(crate) struct Rutas {
    /// `os.path.expanduser("~")`.
    pub home: String,
    /// `~/.gentle-shell/agent`.
    pub agente: String,
    /// `~/.minimax/modelos-locales.json`.
    pub catalogo: String,
}

impl Rutas {
    pub(crate) fn nuevas(entorno: &Entorno) -> Self {
        let home = entorno.expandir("~");
        Self {
            home: home.clone(),
            agente: format!("{home}/.gentle-shell/agent"),
            catalogo: crate::harness_config::ruta_catalogo(&home),
        }
    }
}

/// Si `--ver` vino: el original solo anuncia los cambios, no los escribe.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Modo {
    /// Escribe los cambios.
    Escribir,
    /// `--ver`: solo los anuncia.
    Ver,
}

/// Lo que comparten todas las funciones `asegurar_*`: el modo y la lista de cambios.
pub(crate) struct Estado {
    /// Modo de arranque: `Ver` anuncia sin escribir.
    pub modo: Modo,
    /// `cambios`: rutas que cambiarían, con el HOME sustituido por `~`.
    pub cambios: Vec<String>,
    home: String,
}

impl Estado {
    pub(crate) fn nuevo(home: &str, modo: Modo) -> Self {
        Self {
            modo,
            cambios: Vec::new(),
            home: home.to_owned(),
        }
    }

    /// `ruta.replace(H, "~")`: la ruta con el HOME sustituido, como entra en `cambios`.
    pub(crate) fn anuncio(&self, ruta: &str) -> String {
        ruta.replace(&self.home, "~")
    }
}

/// El `escribir(ruta, texto, modo)` del original: compara, apunta el cambio y en `--ver` solo lo
/// anuncia. Devuelve si hubo cambio; el fallo de disco se propaga (el original ahí dejaría traza).
///
/// # Errors
///
/// Si no se puede crear el temporal, darle permisos o intercambiarlo con el destino.
pub(crate) fn escribir(
    estado: &mut Estado,
    ruta: &str,
    texto: &str,
    modo: Option<u32>,
) -> Result<bool, std::io::Error> {
    if crate::lectura::lee(Path::new(ruta)).as_deref() == Ok(texto) {
        return Ok(false);
    }
    estado.cambios.push(estado.anuncio(ruta));
    if estado.modo == Modo::Ver {
        return Ok(true);
    }
    if let Some(carpeta) = Path::new(ruta).parent() {
        std::fs::create_dir_all(carpeta)?;
    }
    let mut temporal = OsString::from(ruta);
    temporal.push(".tmp");
    let temporal = Path::new(&temporal);
    let mut archivo = std::fs::File::create(temporal)?;
    archivo.write_all(texto.as_bytes())?;
    let modo = match modo {
        Some(modo) => Some(modo),
        None => std::fs::metadata(ruta)
            .ok()
            .map(|meta| meta.permissions().mode() & 0o777),
    };
    if let Some(modo) = modo {
        std::fs::set_permissions(temporal, std::fs::Permissions::from_mode(modo))?;
    }
    std::fs::rename(temporal, ruta)?;
    Ok(true)
}

/// El `escribir_json(ruta, datos, modo)` del original: `json.dumps(indent=2,
/// ensure_ascii=False)` con su salto final.
///
/// # Errors
///
/// Los del [`escribir`] subyacente.
pub(crate) fn escribir_json(
    estado: &mut Estado,
    ruta: &str,
    datos: &Value,
    modo: Option<u32>,
) -> Result<bool, std::io::Error> {
    let texto = format!("{}\n", brida_nucleo::json_py::volcar_con_sangria(datos, 2));
    escribir(estado, ruta, &texto, modo)
}

/// `gentle-shell-config [argumentos…]`: responde la orden o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    match revisar(argumentos, CONOCIDAS, &[]) {
        Revision::Ayuda => {
            let mut salida = std::io::stdout().lock();
            let _ = writeln!(salida, "{AYUDA}");
            return Some(ExitCode::SUCCESS);
        }
        Revision::Desconocida(opcion) => {
            let _ = writeln!(
                std::io::stderr(),
                "gentle-shell-config: opción desconocida «{opcion}»"
            );
            let mut salida = std::io::stdout().lock();
            let _ = writeln!(salida, "{AYUDA}");
            return Some(ExitCode::from(2));
        }
        // INFALLIBLE: esta orden no pasa opciones con valor a `revisar`.
        Revision::SinValor(_) => return Some(ExitCode::from(2)),
        // `Seguir` es todo en orden; `_` cubre cualquier variante futura del enum.
        _ => {}
    }
    let entorno = Entorno::del_proceso().ok()?;
    let rutas = Rutas::nuevas(&entorno);
    if !Path::new(&rutas.agente).is_dir() {
        // Lo crea el propio lanzador en su primer arranque; hasta entonces, nada.
        return Some(ExitCode::SUCCESS);
    }

    // Declina antes de cualquier efecto lo que el original lee y aquí no se puede repetir: el
    // catálogo que `serde_json` no lee igual, los JSON rotos y los archivos que dejarían traza.
    let catalogo = match lee_json(Path::new(&rutas.catalogo)) {
        Lectura::Ausente => {
            let error = std::io::Error::from_raw_os_error(2);
            no_hay_catalogo(&error, &rutas.catalogo);
            None
        }
        Lectura::Error(error) => {
            no_hay_catalogo(&error, &rutas.catalogo);
            None
        }
        Lectura::Declina => return None,
        Lectura::Datos(valor) if json_py::verdadero(Some(&valor)) => {
            let catalogo = valor.as_object()?;
            // La misma comprobación de catálogo que `omp-modelos`: una entrada que esta
            // versión no puede repetir igual que el original (un `mapa` que no es objeto, una
            // reserva de compactación fuera de i64) declinea la orden y responde el original.
            if !crate::harness_config::entradas_fieles(catalogo) {
                return None;
            }
            Some(catalogo.clone())
        }
        // Un catálogo falso (null, 0, "", [] o {}) se salta modelos y settings, como `if catalogo:`.
        Lectura::Datos(_) => None,
    };
    if declina_estados(&rutas) {
        return None;
    }

    let modo = if argumentos.iter().any(|a| a == "--ver") {
        Modo::Ver
    } else {
        Modo::Escribir
    };
    let mut estado = Estado::nuevo(&rutas.home, modo);
    let resultado = aplicar(&mut estado, &rutas, catalogo.as_ref());
    match resultado {
        Ok(()) => {}
        Err(error) => {
            // El original aquí dejaría una traza; esta versión da un motivo visible y sale
            // con 1.
            let _ = writeln!(
                std::io::stderr(),
                "gentle-shell-config: no pude completar ({error}); sigo con lo que hay"
            );
            return Some(ExitCode::from(1));
        }
    }
    if !estado.cambios.is_empty() {
        let prefijo = if estado.modo == Modo::Ver {
            "cambiaría: "
        } else {
            "gentle-shell-config: "
        };
        let mut salida = std::io::stdout().lock();
        let _ = writeln!(salida, "{prefijo}{}", estado.cambios.join(" · "));
    }
    Some(ExitCode::SUCCESS)
}

/// El cuerpo del `main` original: modelos y settings, si hay catálogo.
fn aplicar(
    estado: &mut Estado,
    rutas: &Rutas,
    catalogo: Option<&serde_json::Map<String, Value>>,
) -> Result<(), std::io::Error> {
    if let Some(catalogo) = catalogo {
        models::asegurar_models(estado, rutas, catalogo)?;
        settings::asegurar_settings(estado, rutas, catalogo)?;
    }
    Ok(())
}

/// Un `models.json` o un `settings.json` que no se lee como `json.load`: el original solo captura
/// `FileNotFoundError`, y cualquier otro fallo de lectura o forma le deja traza.
fn declina_estados(rutas: &Rutas) -> bool {
    models::declina(Path::new(&format!("{}/models.json", rutas.agente)))
        || settings::declina(Path::new(&format!("{}/settings.json", rutas.agente)))
}

/// El objeto de un JSON que la precomprobación ya garantizó legible: `{}` si no existe.
///
/// # Errors
///
/// El fallo de apertura o una forma inesperada; la precomprobación las descarta antes de llegar
/// aquí, así que solo se ven si algo cambió bajo los pies.
pub(crate) fn lee_objeto(ruta: &str) -> Result<Map<String, Value>, std::io::Error> {
    match lee_json(Path::new(ruta)) {
        Lectura::Ausente => Ok(Map::new()),
        Lectura::Error(error) => Err(error),
        Lectura::Declina => Err(std::io::Error::other("JSON ilegible para serde_json")),
        Lectura::Datos(valor) => valor
            .as_object()
            .cloned()
            .ok_or_else(|| std::io::Error::other("JSON que no es un objeto")),
    }
}

/// El aviso del catálogo ilegible: `no pude leer el catálogo (<errno>); no toco los modelos`.
fn no_hay_catalogo(error: &std::io::Error, catalogo: &str) {
    let _ = writeln!(
        std::io::stderr(),
        "gentle-shell-config: no pude leer el catálogo ({}); no toco los modelos",
        texto_error(error, catalogo)
    );
}

/// El texto del fallo de apertura que Python pondría entre paréntesis: `[Errno N] motivo: '<ruta>'`.
pub(crate) fn texto_error(error: &std::io::Error, ruta: &str) -> String {
    crate::lectura::error_so(error, Path::new(ruta))
}
