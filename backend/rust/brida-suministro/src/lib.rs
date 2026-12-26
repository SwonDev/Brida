//! Validación local y extracción segura de artefactos de suministro de motores.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use brida_nucleo::motores::{
    digest_archivo, leer_lock, normalizar_paquete, paquete,
    red::{Red, RedReal},
};
use serde_json::Value;

const VERSION_ESQUEMA: &str = "brida.suministro/v1";
const LICENCIA_DESCONOCIDA: &str = "LicenseRef-Desconocida";
const FUENTE_DESCONOCIDA: &str = "desconocida; bloquea la publicación";
static SECUENCIA_TEMP: AtomicU64 = AtomicU64::new(0);

/// Los diez IDs que componen la cadena de suministro de runtimes de Brida.
pub const IDS: [&str; 10] = [
    "omlx",
    "mlx-vlm",
    "rapid-mlx",
    "comfyui",
    "mflux",
    "mlx-audio",
    "acestep",
    "mtplx",
    "megakernel",
    "haru-mlx",
];

#[derive(Debug, Clone, Copy)]
struct Permiso {
    tipo: &'static str,
    repo: &'static str,
    licencia: &'static str,
    paquete_raiz: Option<&'static str>,
}

fn permiso(id: &str) -> Option<Permiso> {
    let (tipo, repo, licencia, paquete_raiz) = match id {
        "omlx" => ("github-release", "jundot/omlx", "Apache-2.0", Some("omlx")),
        "mlx-vlm" => ("pypi", "Neywa-Labs/mlx-vlm", "MIT", Some("mlx-vlm")),
        "rapid-mlx" => (
            "pypi",
            "raullenchai/Rapid-MLX",
            "Apache-2.0",
            Some("rapid-mlx"),
        ),
        "comfyui" => ("github-tag", "Comfy-Org/ComfyUI", "GPL-3.0-only", None),
        "mflux" => ("pypi", "mflux-community/mflux", "MIT", Some("mflux")),
        "mlx-audio" => ("pypi", "Neywa-Labs/mlx-audio", "MIT", Some("mlx-audio")),
        "acestep" => ("github-tag", "ace-step/ACE-Step-1.5", "MIT", None),
        "mtplx" => ("pypi", "youssofal/MTPLX", "Apache-2.0", Some("mtplx")),
        "megakernel" => (
            "github-commit",
            "dangxingyu/megakernel-zoo",
            "Apache-2.0",
            None,
        ),
        "haru-mlx" => ("github-tag", "higurashi-ai/Haru", "Apache-2.0", None),
        _ => return None,
    };
    Some(Permiso {
        tipo,
        repo,
        licencia,
        paquete_raiz,
    })
}

/// Error con código estable para CI y diagnóstico en español.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ErrorSuministro {
    /// Código de salida de la clase de error.
    pub codigo: u8,
    /// Diagnóstico con puntero a ruta y campo.
    pub mensaje: String,
}

impl fmt::Display for ErrorSuministro {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.mensaje)
    }
}

impl std::error::Error for ErrorSuministro {}

/// Resultado estructural de una validación de datos y SBOM.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Informe {
    /// Identificadores verificados en esta pasada.
    pub ids: Vec<String>,
    /// Número de paquetes inventariados en los locks seleccionados.
    pub paquetes: usize,
    /// Número de componentes cuya licencia no se pudo comprobar.
    pub licencias_desconocidas: usize,
}

#[derive(Debug)]
struct ManifiestoVerificado {
    version: String,
    repo: String,
    commit: String,
    url: String,
    sha_asset: String,
    bytes_asset: u64,
    paquetes: BTreeMap<String, (String, Vec<String>)>,
    sbom_path: PathBuf,
}

#[derive(Debug, Clone, Copy)]
struct ResolverValidado<'a> {
    tipo: &'a str,
    repo: &'a str,
    version: &'a str,
    commit: &'a str,
    tag: &'a str,
}

#[derive(Debug)]
struct ManifiestoCargado {
    valor: Value,
    permiso: Permiso,
    relativa: String,
    version: String,
    repo: String,
    commit: String,
}

#[derive(Debug)]
struct ArtefactoVerificado {
    url: String,
    sha_asset: String,
    bytes: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CrearCarpetaTemporal {
    SiFalta,
    ExigirExistente,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum UsoRutaTemporal {
    LeerExistente,
    CrearNueva,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CoberturaNotice {
    Subconjunto,
    Completa,
}

type InventarioSbom = BTreeMap<String, (String, BTreeSet<String>)>;
type PaquetesLock = BTreeMap<String, (String, Vec<String>)>;

fn error(
    codigo: u8,
    ruta: &str,
    campo: impl fmt::Display,
    detalle: impl fmt::Display,
) -> ErrorSuministro {
    ErrorSuministro {
        codigo,
        mensaje: format!("{ruta}#{campo}: {detalle}"),
    }
}

fn json_desde(ruta: &Path, relativa: &str) -> Result<Value, ErrorSuministro> {
    let bytes =
        fs::read(ruta).map_err(|e| error(10, relativa, "", format!("no se puede leer: {e}")))?;
    serde_json::from_slice(&bytes)
        .map_err(|e| error(10, relativa, "", format!("JSON inválido: {e}")))
}

fn campo_str<'a>(
    valor: &'a Value,
    nombre: &str,
    ruta: &str,
    prefijo: &str,
) -> Result<&'a str, ErrorSuministro> {
    valor
        .get(nombre)
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| {
            error(
                10,
                ruta,
                format!("{prefijo}/{nombre}"),
                "falta un texto no vacío",
            )
        })
}

fn campo_u64(
    valor: &Value,
    nombre: &str,
    ruta: &str,
    prefijo: &str,
) -> Result<u64, ErrorSuministro> {
    valor
        .get(nombre)
        .and_then(Value::as_u64)
        .filter(|n| *n > 0)
        .ok_or_else(|| {
            error(
                10,
                ruta,
                format!("{prefijo}/{nombre}"),
                "falta un entero positivo",
            )
        })
}

fn es_sha256(valor: &str) -> bool {
    valor.len() == 64
        && valor
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn serial_uuid_valido(valor: &str) -> bool {
    let Some(uuid) = valor.strip_prefix("urn:uuid:") else {
        return false;
    };
    uuid.len() == 36
        && uuid.bytes().enumerate().all(|(indice, byte)| {
            if matches!(indice, 8 | 13 | 18 | 23) {
                byte == b'-'
            } else {
                byte.is_ascii_hexdigit()
            }
        })
}

fn ruta_relativa(
    root: &Path,
    relativa: &str,
    informe: &str,
    campo: &str,
) -> Result<PathBuf, ErrorSuministro> {
    let ruta = Path::new(relativa);
    if relativa.is_empty()
        || ruta.is_absolute()
        || ruta
            .components()
            .any(|parte| !matches!(parte, Component::Normal(_)))
    {
        return Err(error(
            11,
            informe,
            campo,
            "la ruta debe ser relativa, normalizada y sin '..'",
        ));
    }
    Ok(root.join(ruta))
}

fn ruta_dentro(
    root: &Path,
    ruta: &Path,
    informe: &str,
    campo: &str,
) -> Result<(), ErrorSuministro> {
    let canon_root = root
        .canonicalize()
        .map_err(|e| error(11, informe, campo, format!("raíz no accesible: {e}")))?;
    let canon_ruta = ruta
        .canonicalize()
        .map_err(|e| error(11, informe, campo, format!("ruta no accesible: {e}")))?;
    if !canon_ruta.starts_with(&canon_root) {
        return Err(error(
            11,
            informe,
            campo,
            "la ruta sale de la raíz del borrador",
        ));
    }
    Ok(())
}

#[path = "suministro/descarga.rs"]
mod descarga;
#[path = "suministro/extraccion.rs"]
mod extraccion;
#[path = "suministro/lock.rs"]
mod lock;
#[path = "suministro/manifiesto.rs"]
mod manifiesto;
#[path = "suministro/sbom_notice.rs"]
mod sbom_notice;

pub use descarga::{
    anotar_rueda_local, descargar_id, descargar_verificado, descargar_y_extraer, preparar_id,
};
pub use extraccion::{extraer_verificado, instalar_id};

fn verificar_uno(root: &Path, id: &str) -> Result<(ManifiestoVerificado, usize), ErrorSuministro> {
    let datos = manifiesto::cargar_manifiesto_validado(root, id)?;
    let artefacto = manifiesto::validar_artefacto(&datos.valor, &datos)?;
    let paquetes = lock::validar_lock_manifesto(root, id, &datos.valor, &datos, &artefacto)?;
    let (sbom_rel, sbom_path) =
        sbom_notice::ruta_sbom_manifesto(root, &datos.valor, &datos.relativa)?;
    let datos = ManifiestoVerificado {
        version: datos.version,
        repo: datos.repo,
        commit: datos.commit,
        url: artefacto.url,
        sha_asset: artefacto.sha_asset,
        bytes_asset: artefacto.bytes,
        paquetes,
        sbom_path,
    };
    let desconocidas = sbom_notice::validar_sbom(root, id, &datos, &sbom_rel)?;
    Ok((datos, desconocidas))
}

/// Comprueba los manifiestos, locks hash, SBOM y NOTICE de los IDs indicados.
///
/// Los IDs son obligatorios para que una fusión serial valide solo el subconjunto que le toca.
/// La validación no consulta la red ni instala paquetes.
///
/// # Errors
///
/// Devuelve un diagnóstico con código distinto de cero ante datos ausentes, divergentes o fuera
/// de allowlist.
pub fn verificar(root: &Path, ids: &[String]) -> Result<Informe, ErrorSuministro> {
    if ids.is_empty() {
        return Err(error(
            2,
            "datos/suministro",
            "/ids",
            "indica IDs explícitos o usa el CLI sin --ids para verificar los diez",
        ));
    }
    let mut vistos = BTreeSet::new();
    let mut manifiestos = BTreeMap::new();
    let mut licencias_desconocidas = 0;
    let mut paquetes = 0;
    for id in ids {
        if !vistos.insert(id.as_str()) {
            return Err(error(
                2,
                "datos/suministro",
                "/ids",
                format!("ID duplicado: {id}"),
            ));
        }
        let (manifiesto, desconocidas) = verificar_uno(root, id)?;
        paquetes += manifiesto.paquetes.len();
        licencias_desconocidas += desconocidas;
        manifiestos.insert(id.clone(), manifiesto);
    }
    sbom_notice::validar_notice(root, ids, &manifiestos)?;
    Ok(Informe {
        ids: ids.to_vec(),
        paquetes,
        licencias_desconocidas,
    })
}

/// Decide si el inventario verificado puede promoverse.
///
/// La verificación estructural sigue disponible para consumidores que necesiten mostrar o
/// revisar inventarios con licencias pendientes; la promoción sí falla cerrada.
///
/// # Errors
///
/// Devuelve código 3 cuando hay licencias desconocidas pendientes de resolución.
pub fn validar_promocion(informe: &Informe) -> Result<(), ErrorSuministro> {
    if informe.licencias_desconocidas > 0 {
        return Err(error(
            3,
            "datos/suministro/sbom",
            "/components/licenses",
            "promoción bloqueada: hay licencias LicenseRef-Desconocida",
        ));
    }
    Ok(())
}

fn manifiesto_para_consumo(root: &Path, id: &str) -> Result<ManifiestoVerificado, ErrorSuministro> {
    let (manifiesto, _) = verificar_uno(root, id)?;
    let mut manifiestos = BTreeMap::new();
    manifiestos.insert(id.to_owned(), manifiesto);
    sbom_notice::validar_notice(root, &[id.to_owned()], &manifiestos)?;
    manifiestos.remove(id).ok_or_else(|| {
        error(
            10,
            "datos/suministro/manifiestos",
            id,
            "manifiesto no verificado",
        )
    })
}
