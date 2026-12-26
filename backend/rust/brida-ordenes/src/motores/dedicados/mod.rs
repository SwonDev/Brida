//! Los mantenedores de los motores dedicados (`splash-`, `strata-`, `magnitude-`, `megakernel-` y
//! `qwegn-actualizar`).
//!
//! Como `motores-registro-actualizar`, Rust atiende lo que solo lee e informa: la ayuda y los
//! argumentos, el estado de cada uno y las pasadas que no consultan la red ni prueban nada
//! (Megakernel bloqueado por síntomas). Lo que consulta GitHub, compila, instala, lanza el banco o
//! la prueba de humo con un modelo real sigue en Python: esas órdenes declinan al original antes de
//! tocar nada. Si una pasada nativa topa con algo que el original no atiende (un JSON con otra
//! forma, un estado que no se puede anotar), suelta el candado, descarta su salida y declina, para
//! que el original lo repita y falle a su manera.

use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use brida_nucleo::argumentos::atender;
use brida_nucleo::{Cerrojo, RutasBrida};
use serde_json::{Map, Value};

use crate::paquete;

pub(crate) mod magnitude;
pub(crate) mod megakernel;
pub(crate) mod qwegn;
pub(crate) mod splash;
pub(crate) mod strata;

/// El vacío tipográfico de los originales (`x or '—'`).
const RAYA: &str = "—";

/// Si la orden toma el candado de su pasada (`with candado(nombre)` del original).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Candado {
    Con,
    Sin,
}

/// Lo que deja una orden nativa: su stdout, su stderr y el código de salida.
#[derive(Debug, Default)]
pub(crate) struct Salida {
    pub(crate) stdout: String,
    pub(crate) stderr: String,
    pub(crate) codigo: u8,
}

impl Salida {
    /// Una línea en stdout, como `print`.
    pub(crate) fn linea(&mut self, texto: &str) {
        self.stdout.push_str(texto);
        self.stdout.push('\n');
    }

    fn emitir(&self) -> ExitCode {
        let _ = std::io::stdout().lock().write_all(self.stdout.as_bytes());
        let _ = std::io::stderr().lock().write_all(self.stderr.as_bytes());
        ExitCode::from(self.codigo)
    }
}

/// La forma común de un mantenedor: `revisar` de la ayuda y los argumentos, las rutas de
/// `_brida_lib()` y, con el candado de la pasada tomado (`util.candado(nombre)`), el trabajo nativo.
/// `trabajo` devuelve `None` para declinar; entonces el candado se suelta antes de derivar.
pub(crate) fn ejecutar(
    nombre: &str,
    argumentos: &[String],
    ayuda: &str,
    opciones: &[&str],
    candado_pasada: Candado,
    trabajo: impl FnOnce(&RutasBrida) -> Option<Salida>,
) -> Option<ExitCode> {
    if let Some(codigo) = atender(nombre, argumentos, ayuda, (opciones, &[])) {
        return Some(ExitCode::from(codigo));
    }
    // Sin rutas, el `import` del original tampoco resuelve: sale con error, como los actualizadores.
    let Some(rutas) = paquete::rutas_brida_lib(nombre) else {
        return Some(ExitCode::FAILURE);
    };
    let candado = if candado_pasada == Candado::Con {
        Some(candado(&rutas, nombre).ok()?)
    } else {
        None
    };
    let hecho = trabajo(&rutas);
    drop(candado);
    hecho.map(|salida| salida.emitir())
}

/// Una orden que sigue en Python: Rust solo revisa la ayuda y los argumentos (lo mismo que haría el
/// original antes de nada) y, si la orden sigue, declina.
pub(crate) fn declinar(
    nombre: &str,
    argumentos: &[String],
    ayuda: &str,
    opciones: &[&str],
) -> Option<ExitCode> {
    atender(nombre, argumentos, ayuda, (opciones, &[])).map(ExitCode::from)
}

/// `util.candado(nombre)`: el candado bloqueante de la pasada en el estado local de este Mac.
fn candado(rutas: &RutasBrida, nombre: &str) -> Result<Cerrojo, brida_nucleo::Error> {
    let ruta = Path::new(rutas.home())
        .join(".local/state/modelos-motores/candados")
        .join(format!("{nombre}.lock"));
    Cerrojo::tomar(&ruta)
}

/// `{H}/AI/runtimes/<motor>`: la raíz de un motor dedicado bajo el HOME en uso.
pub(crate) fn raiz_home(rutas: &RutasBrida, motor: &str) -> PathBuf {
    Path::new(rutas.home()).join("AI/runtimes").join(motor)
}

/// `os.readlink(ruta) if os.path.islink(ruta) else None`, con el texto tal cual del enlace.
pub(crate) fn enlace(ruta: &Path) -> Option<String> {
    let metadatos = std::fs::symlink_metadata(ruta).ok()?;
    if !metadatos.file_type().is_symlink() {
        return None;
    }
    Some(
        std::fs::read_link(ruta)
            .ok()?
            .to_string_lossy()
            .into_owned(),
    )
}

/// `valor or '—'` de un texto opcional.
pub(crate) fn o_raya(valor: Option<&str>) -> &str {
    valor.filter(|v| !v.is_empty()).unwrap_or(RAYA)
}

/// `json.load(open(ruta))` cuando el original no atrapa el error: `None` si no se puede leer o no
/// es JSON (el original sale con su traza y se declina).
pub(crate) fn cargar_json(ruta: &Path) -> Option<Value> {
    serde_json::from_slice(&std::fs::read(ruta).ok()?).ok()
}

/// Los campos de `anotar_estado`, en orden.
pub(crate) fn campos<const N: usize>(pares: [(&str, Value); N]) -> Map<String, Value> {
    pares
        .into_iter()
        .map(|(clave, valor)| (clave.to_owned(), valor))
        .collect()
}

/// `f"{valor}"` de Python para un valor sacado de un JSON, o `None` si es una lista o un objeto
/// (su `repr` solo lo reproduce el original).
pub(crate) fn texto_py(valor: Option<&Value>) -> Option<String> {
    brida_nucleo::json_py::str_py(valor)
}

/// Los primeros `n` caracteres, como `texto[:n]`.
pub(crate) fn primeros(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}
