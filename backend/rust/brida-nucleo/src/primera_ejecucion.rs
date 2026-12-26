//! Asistente de primera ejecución (`gestor_modelos/primera_ejecucion.py`): `detectar` lee el Mac,
//! las cinco raíces con su espacio y permisos, los motores y los modelos; `guardar` valida cada raíz
//! por separado y escribe `raices.json` solo con la confirmación del usuario.
//!
//! `guardar` es nativo solo en una prueba aislada (`GESTOR_PRUEBA`): ahí únicamente escribe
//! `raices.json` y su copia. Fuera de ella también reescribe `almacenamiento.json` y `rutas.env` y
//! prepara «Acceso almacenamiento.app»: eso lo sigue haciendo el original.

use std::collections::HashSet;
use std::ffi::OsString;
use std::os::unix::fs::MetadataExt as _;
use std::process::Command;
use std::time::Duration;

use serde_json::{Map, Value};

use crate::almacenamiento::{self, Confianza, IdentidadRaiz};
use crate::estado::Fallo;
use crate::json_py;
use crate::montajes;
use crate::motores::{catalogo, deteccion};
use crate::posix;
use crate::rutas::{Aislamiento, CLAVES_RAICES, Existencia, RechazoBiblioteca};
use crate::sondas::{self, Sonda};
use crate::{RutasBrida, procesos};

/// Versión del contrato.
pub const VERSION_CONTRATO: i64 = 1;
/// Tope de la entrada por stdin, en caracteres.
pub const MAX_STDIN: usize = 4096;
/// Lo que `detectar` puede revisar.
const COMPROBACIONES: [&str; 5] = ["mac", "disco", "raices", "motores", "modelos"];
/// Por debajo de esto, una raíz en el disco del Mac avisa de que queda poco espacio.
const AVISO_ESPACIO_GIB: i32 = 20;
/// Raíces con aviso `red` (C0): las de datos.
const RAICES_DE_DATOS: [&str; 3] = ["nvme", "hf_hub", "generaciones"];
/// Plazo de `sysctl` y `sw_vers`.
const PLAZO_ORDEN: Duration = Duration::from_secs(5);
const MENSAJE_RUNTIMES_EN_RED: &str = "Los motores se instalan en un disco de este Mac: lo que se ejecuta desde una carpeta de red hereda la confianza del otro equipo. En la red puedes guardar modelos, cachés y generaciones. No se ha guardado nada.";

/// Papel de cada raíz para la interfaz.
fn papel(clave: &str) -> &str {
    match clave {
        "nvme" => "Biblioteca",
        "hf_hub" => "Caché de Hugging Face",
        "runtimes" => "Instalaciones de motores",
        "generaciones" => "Salidas del Estudio",
        "estado" => "Estado del servicio",
        otra => otra,
    }
}

/// Texto de cada aviso.
const fn mensaje_aviso(aviso: Aviso) -> &'static str {
    match aviso {
        Aviso::Red => {
            "Los modelos se leen por la red; la ejecución usa este Mac. Puede ser más lento y se pausa si la red cae."
        }
        Aviso::Interno => "La raíz está en el disco del Mac y queda poco espacio libre.",
        Aviso::Lento => {
            "Su almacenamiento tarda demasiado en responder: puede estar lento o desconectado."
        }
    }
}

const MENSAJE_DESCONECTADO: &str = "Se guardó la configuración, pero su volumen dejó de responder justo después. Conéctalo antes de usar Brida o vuelve a elegir la carpeta.";

/// Avisos que no impiden guardar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Aviso {
    Red,
    Interno,
    Lento,
}

impl Aviso {
    const fn texto(self) -> &'static str {
        match self {
            Self::Red => "red",
            Self::Interno => "interno",
            Self::Lento => "lento",
        }
    }
}

/// `{"version_contrato": 1, "estado": "error", "error": {"codigo", "mensaje"}}`.
#[must_use]
pub fn error(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut e = Map::new();
    e.insert("codigo".to_owned(), Value::from(codigo));
    e.insert("mensaje".to_owned(), Value::from(mensaje));
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    m.insert("estado".to_owned(), Value::from("error"));
    m.insert("error".to_owned(), Value::Object(e));
    m
}

fn ok() -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    m.insert("estado".to_owned(), Value::from("ok"));
    m.insert("error".to_owned(), Value::Null);
    m
}

/// Lo que se mide de una carpeta: espacio libre y permiso de escritura (`_espacio`).
#[derive(Debug, Clone, Copy, PartialEq)]
struct Espacio {
    libre_bytes: Option<u64>,
    total_bytes: Option<u64>,
    escribible: bool,
    lento: bool,
}

impl Espacio {
    const VACIO: Self = Self {
        libre_bytes: None,
        total_bytes: None,
        escribible: false,
        lento: false,
    };

    fn libre_gib(&self) -> Option<f64> {
        self.libre_bytes.map(gib)
    }

    /// Los campos del contrato por raíz, sin `lento` (que va en el aviso).
    fn campos(&self) -> [(&'static str, Value); 4] {
        [
            ("libre_gib", opcional(self.libre_gib())),
            ("total_gib", opcional(self.total_bytes.map(gib))),
            (
                "libre_bytes",
                self.libre_bytes.map_or(Value::Null, Value::from),
            ),
            ("escribible", Value::from(self.escribible)),
        ]
    }
}

/// `round(bytes / 2**30, 1)`.
fn gib(bytes: u64) -> f64 {
    #[expect(
        clippy::as_conversions,
        clippy::cast_precision_loss,
        reason = "como la división real de Python: por encima de 2^53 bytes se pierde precisión igual"
    )]
    let valor = bytes as f64 / f64::from(1_u32 << 30);
    json_py::redondear(valor, 1)
}

fn opcional(valor: Option<f64>) -> Value {
    valor.map_or(Value::Null, Value::from)
}

/// Si `raices.json` declara la biblioteca (`"nvme" in cfg`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Configurada {
    Si,
    No,
}

/// Lo que comparten las dos órdenes: las rutas y la forma de sondear.
struct Asistente<'a> {
    rutas: &'a RutasBrida,
}

impl Asistente<'_> {
    fn home(&self) -> &str {
        self.rutas.entorno().home_para_expandir()
    }

    fn cwd(&self) -> &str {
        self.rutas.entorno().cwd()
    }

    /// `_accesible`: la sonda tri-estado, siguiendo enlaces.
    fn accesible(&self, ruta: &str) -> bool {
        !montajes::inaccesible(ruta, self.home(), self.cwd())
    }

    /// `_volumen_de`: `/Volumes/<nombre>` del que cuelga la ruta, o `None` si es local.
    fn volumen_de(&self, ruta: &str) -> Option<String> {
        let resuelta = if self.accesible(ruta) {
            self.rutas.entorno().real(ruta)
        } else {
            self.rutas.entorno().absoluta(ruta)
        };
        let partes: Vec<&str> = resuelta.split('/').collect();
        (partes.len() >= 3 && partes.get(1) == Some(&"Volumes"))
            .then(|| partes.get(..3).map_or_default(|p| p.join("/")))
    }

    /// `_montado`.
    fn montado(&self, volumen: Option<&str>, ruta: &str) -> bool {
        self.accesible(ruta) && volumen.is_none_or(posix::es_montaje)
    }

    /// `_espacio`: del primer ancestro que existe, sin `access()`.
    fn espacio(&self, ruta: &str) -> Espacio {
        let volumen = self.volumen_de(ruta);
        if !self.montado(volumen.as_deref(), ruta) {
            return Espacio {
                lento: volumen.is_some() && !self.accesible(ruta),
                ..Espacio::VACIO
            };
        }
        let mut ancestro = ruta.to_owned();
        while !posix::existe(&ancestro) {
            let padre = posix::directorio(&ancestro);
            if padre == ancestro {
                break;
            }
            ancestro = padre;
        }
        let (libre, total) = uso_disco(&ancestro).map_or((None, None), |(l, t)| (Some(l), Some(t)));
        let escritura = sondas::sonda_escritura(&ancestro, self.cwd());
        Espacio {
            libre_bytes: libre,
            total_bytes: total,
            escribible: escritura == Sonda::Si,
            lento: escritura == Sonda::Lento,
        }
    }

    fn identidad(&self, ruta: &str) -> Result<IdentidadRaiz, Fallo> {
        almacenamiento::identidad_raiz(ruta, self.rutas.entorno(), None)
            .map_err(|_| Fallo::Original)
    }

    /// `_raiz`: la ficha de una raíz.
    fn raiz(&self, clave: &str, ruta: &str) -> Result<Value, Fallo> {
        let volumen = self.volumen_de(ruta);
        let espacio = self.espacio(ruta);
        let aviso = aviso(clave, &espacio, &self.identidad(ruta)?);
        let mut ficha = Map::new();
        ficha.insert("clave".to_owned(), Value::from(clave));
        ficha.insert("papel".to_owned(), Value::from(papel(clave)));
        ficha.insert("ruta".to_owned(), Value::from(ruta));
        ficha.insert(
            "existe".to_owned(),
            Value::from(self.accesible(ruta) && posix::es_directorio(ruta)),
        );
        ficha.insert(
            "montado".to_owned(),
            Value::from(self.montado(volumen.as_deref(), ruta)),
        );
        ficha.insert(
            "volumen".to_owned(),
            volumen.map_or(Value::Null, Value::from),
        );
        ficha.insert(
            "aviso".to_owned(),
            aviso.map_or(Value::Null, |a| Value::from(a.texto())),
        );
        for (k, v) in espacio.campos() {
            ficha.insert(k.to_owned(), v);
        }
        Ok(Value::Object(ficha))
    }

    /// `_carpetas_ai`: las bibliotecas declaradas y las de los volúmenes montados con `AI` o el
    /// marcador `.brida-volumen`, sin el disco del Mac si está protegido y sin repetir.
    fn carpetas_ai(&self) -> Result<Vec<String>, Fallo> {
        let config = self.rutas.config();
        let mut carpetas = self
            .rutas
            .bibliotecas_declaradas(&config)
            .map_err(|_| Fallo::excepcion())?;
        let raiz_volumenes = self.rutas.entorno().raiz_volumenes();
        let mut volumenes: Vec<String> =
            std::fs::read_dir(raiz_volumenes).map_or_default(|entradas| {
                entradas
                    .flatten()
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            });
        volumenes.sort();
        for volumen in volumenes {
            let raiz_vol = posix::unir(raiz_volumenes, &[&volumen]);
            if !self.accesible(&raiz_vol) || !posix::es_montaje(&raiz_vol) {
                continue;
            }
            if !(posix::es_directorio(&posix::unir(&raiz_vol, &["AI"]))
                || posix::existe(&posix::unir(&raiz_vol, &[".brida-volumen"])))
            {
                continue;
            }
            carpetas.push(posix::unir(&raiz_vol, &["AI"]));
        }
        let mut vistas = std::collections::HashSet::new();
        carpetas
            .retain(|c| vistas.insert(c.clone()) && self.rutas.rechazo_de_biblioteca(c).is_none());
        Ok(carpetas)
    }

    /// `_por_defecto` con la biblioteca ya en texto.
    fn por_defecto(
        &self,
        clave: &str,
        nvme: &str,
        configurada: Configurada,
    ) -> Result<String, String> {
        Ok(match clave {
            "nvme" => nvme.to_owned(),
            "hf_hub" => posix::unir(nvme, &["huggingface", "hub"]),
            "runtimes" => self.rutas.runtimes_por_defecto(nvme),
            "generaciones" => posix::unir(nvme, &["generaciones"]),
            _ => {
                let aislar = if self.rutas.home_ajeno() && configurada == Configurada::No {
                    Aislamiento::Aislar
                } else {
                    Aislamiento::Compartir
                };
                self.rutas.estado_por_defecto(nvme, aislar)?
            }
        })
    }

    /// `_valores`: las raíces efectivas de una configuración cruda, sin exigir que existan.
    /// `Err(Ok(mensaje))` es el `RaicesInvalidas` del original; `Err(Err(fallo))`, otra excepción.
    fn valores(
        &self,
        cfg: &Map<String, Value>,
    ) -> Result<Vec<(String, String)>, Result<String, Fallo>> {
        let nvme = match cfg.get("nvme") {
            Some(valor) if json_py::verdadero(Some(valor)) => valor.clone(),
            _ => Value::from(
                self.rutas
                    .detectar_nvme()
                    .map_err(|_| Err(Fallo::excepcion()))?,
            ),
        };
        let configurado = if cfg.contains_key("nvme") {
            Configurada::Si
        } else {
            Configurada::No
        };
        let mut crudos = Vec::new();
        for clave in CLAVES_RAICES {
            let crudo = match cfg.get(clave) {
                Some(valor) if json_py::verdadero(Some(valor)) => valor.clone(),
                _ if clave == "nvme" => nvme.clone(),
                // Python une rutas con la biblioteca: otra cosa que un texto es un `TypeError`.
                _ => {
                    let texto = nvme.as_str().ok_or(Err(Fallo::excepcion()))?;
                    Value::from(self.por_defecto(clave, texto, configurado).map_err(Ok)?)
                }
            };
            crudos.push((clave, crudo));
        }
        crudos
            .into_iter()
            .map(|(clave, crudo)| {
                self.rutas
                    .normalizar_raiz(clave, &crudo, Existencia::Diferir)
                    .map(|r| (clave.to_owned(), r))
                    .map_err(Ok)
            })
            .collect()
    }

    /// `runtimes_a_conservar`: si `anterior` tiene algún motor instalado que falta en `nueva`. Una
    /// carpeta en red nunca se conserva.
    fn deja_motores_atras(&self, anterior: &str, nueva: &str) -> bool {
        if montajes::comparable(anterior) == montajes::comparable(nueva)
            || !self.accesible(anterior)
            || montajes::en_volumen_de_red(&self.rutas.entorno().real(anterior))
        {
            return false;
        }
        let instalados = self.instalaciones(anterior);
        !instalados.is_empty() && !instalados.is_subset(&self.instalaciones(nueva))
    }

    /// `_crear_raiz_modelos`: la carpeta de modelos, si falta y su disco está disponible.
    fn crear_raiz_modelos(&self, raiz: &str) -> Result<(), ()> {
        let punto = almacenamiento::volumen_de_la_ruta(raiz);
        if self.accesible(raiz) && (punto == "/" || posix::es_montaje(&punto)) {
            std::fs::create_dir_all(raiz).map_err(|_| ())?;
        }
        Ok(())
    }

    /// `_instalaciones`: las carpetas de motores de `carpeta`; vacío si no existe o no contesta.
    fn instalaciones(&self, carpeta: &str) -> HashSet<OsString> {
        if !self.accesible(carpeta) {
            return HashSet::new();
        }
        std::fs::read_dir(carpeta).map_or_default(|entradas| {
            entradas
                .flatten()
                .filter(|e| e.file_type().is_ok_and(|t| t.is_dir() || t.is_symlink()))
                .map(|e| e.file_name())
                .filter(|nombre| !nombre.as_encoded_bytes().starts_with(b"."))
                .collect()
        })
    }

    /// `_problema_raiz`: por qué no vale una raíz, o `None`.
    fn problema_raiz(&self, clave: &str, ruta: &str) -> Result<Option<(String, String)>, Fallo> {
        let papel = papel(clave);
        let limpia = self.rutas.entorno().expandir(strip_py(ruta));
        if !limpia.starts_with('/') || limpia.split('/').any(|p| p == "..") {
            return Ok(Some((
                "ruta_invalida".to_owned(),
                format!(
                    "La carpeta de «{papel}» debe ser una ruta completa, sin «..». No se ha guardado nada."
                ),
            )));
        }
        if clave == "nvme"
            && self.rutas.rechazo_de_biblioteca(&limpia) == Some(RechazoBiblioteca::RutaInvalida)
        {
            return Ok(Some((
                "ruta_invalida".to_owned(),
                format!(
                    "«{papel}» no puede ser la raíz de un disco: elige una carpeta dentro de él. No se \
                     ha guardado nada."
                ),
            )));
        }
        if montajes::montajes().is_empty() {
            return Ok(Some((
                "red_sin_comprobar".to_owned(),
                format!(
                    "No se puede leer la tabla de montajes de este Mac y no se puede comprobar en qué \
                     volumen está «{papel}» ni descartar que esté en la red. Vuelve a intentarlo. No se \
                     ha guardado nada."
                ),
            )));
        }
        let identidad = self.identidad(&limpia)?;
        if clave == "runtimes" && identidad.tipo == "red" {
            return Ok(Some((
                "runtimes_en_red".to_owned(),
                MENSAJE_RUNTIMES_EN_RED.to_owned(),
            )));
        }
        if identidad.confianza == Confianza::Colgado {
            return Ok(Some((
                "volumen_no_montado".to_owned(),
                format!(
                    "El almacenamiento de «{papel}» no responde. Revisa su conexión y vuelve a \
                     intentarlo. No se ha guardado nada."
                ),
            )));
        }
        let volumen = self.volumen_de(&limpia);
        if identidad.confianza == Confianza::Desconectado
            || !self.montado(volumen.as_deref(), &limpia)
        {
            let nombre = volumen
                .or_else(|| identidad.punto.clone().filter(|p| !p.is_empty()))
                .unwrap_or_else(|| limpia.clone());
            return Ok(Some((
                "volumen_no_montado".to_owned(),
                format!(
                    "El volumen {nombre} de «{papel}» no está conectado. Conéctalo y vuelve a \
                     intentarlo. No se ha guardado nada."
                ),
            )));
        }
        if clave != "runtimes" && self.rutas.en_disco_protegido(&limpia) {
            return Ok(Some((
                "disco_interno_protegido".to_owned(),
                "El disco del Mac está protegido: elige otro volumen para esta carpeta o desactiva \
                 la protección en Ajustes › Almacenamiento. No se ha guardado nada."
                    .to_owned(),
            )));
        }
        let mut ancestro = limpia;
        while !posix::existe_sin_seguir(&ancestro) {
            ancestro = posix::directorio(&ancestro);
        }
        if !posix::es_directorio(&ancestro) {
            return Ok(Some((
                "ruta_invalida".to_owned(),
                format!(
                    "«{papel}» no se puede crear ni usar: «{ancestro}» es un archivo, no una carpeta. \
                     No se ha guardado nada."
                ),
            )));
        }
        Ok(match sondas::sonda_escritura(&ancestro, self.cwd()) {
            Sonda::Si => None,
            Sonda::Lento => Some((
                "volumen_lento".to_owned(),
                format!(
                    "El almacenamiento de {ancestro} no responde a tiempo: puede estar lento o \
                     desconectado. Revisa su conexión y vuelve a intentarlo. No se ha guardado nada."
                ),
            )),
            _ => Some((
                "sin_permiso".to_owned(),
                format!(
                    "No se puede escribir en «{papel}» ({ancestro}). Revisa sus permisos. No se ha \
                     guardado nada."
                ),
            )),
        })
    }

    /// `_sigue_conectada`: un sondeo nuevo, sin la caché de la validación.
    fn sigue_conectada(&self, ruta: &str) -> bool {
        let volumen = self.volumen_de(ruta);
        montajes::responde_ahora(ruta) && volumen.as_deref().is_none_or(posix::es_montaje)
    }
}

/// `_aviso`: `red` (raíz de datos en red), `lento` o `interno` (disco del Mac con poco espacio).
fn aviso(clave: &str, espacio: &Espacio, identidad: &IdentidadRaiz) -> Option<Aviso> {
    if identidad.tipo == "red" && RAICES_DE_DATOS.contains(&clave) {
        return Some(Aviso::Red);
    }
    if espacio.lento {
        return Some(Aviso::Lento);
    }
    let umbral = f64::from(AVISO_ESPACIO_GIB);
    espacio
        .libre_gib()
        .filter(|libre| *libre < umbral && identidad.tipo == "local")
        .map(|_| Aviso::Interno)
}

/// `shutil.disk_usage(ruta)`: `(libre, total)` en bytes, de `statvfs`.
fn uso_disco(ruta: &str) -> Option<(u64, u64)> {
    let c = std::ffi::CString::new(ruta).ok()?;
    let mut datos = std::mem::MaybeUninit::<libc::statvfs>::uninit();
    // SAFETY: `c` es una cadena C válida y `datos` un búfer del tamaño de `statvfs`.
    let rc = unsafe { libc::statvfs(c.as_ptr(), datos.as_mut_ptr()) };
    if rc != 0 {
        return None;
    }
    // SAFETY: `statvfs` devolvió 0, así que rellenó la estructura.
    let datos = unsafe { datos.assume_init() };
    let bloque = datos.f_frsize;
    Some((
        u64::from(datos.f_bavail).saturating_mul(bloque),
        u64::from(datos.f_blocks).saturating_mul(bloque),
    ))
}

/// `str.strip()` de Python: espacios Unicode y separadores de información `\u{1c}`–`\u{1f}`.
#[must_use]
pub fn strip_py(texto: &str) -> &str {
    texto.trim_matches(|c: char| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
}

/// `subprocess.run(orden, capture_output=True, text=True, timeout=5).stdout.strip() or None`;
/// no lanzarla o agotar el plazo es `None`. Una salida que no es UTF-8 lanza en el original y su
/// mensaje solo lo da él.
fn salida_de(programa: &str, argumentos: &[&str]) -> Result<Option<String>, Fallo> {
    let Ok(Some(terminado)) =
        procesos::con_plazo(Command::new(programa).args(argumentos), PLAZO_ORDEN)
    else {
        return Ok(None);
    };
    let texto = String::from_utf8(terminado.stdout).map_err(|_| Fallo::Original)?;
    let texto = texto.replace("\r\n", "\n").replace('\r', "\n");
    let limpio = strip_py(&texto);
    Ok((!limpio.is_empty()).then(|| limpio.to_owned()))
}

/// `_mac`.
fn mac() -> Result<Value, Fallo> {
    // SAFETY: `sysconf` solo lee constantes del sistema.
    let paginas = unsafe { libc::sysconf(libc::_SC_PHYS_PAGES) };
    // SAFETY: ídem.
    let tamano = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
    let ram = u64::try_from(paginas)
        .ok()
        .zip(u64::try_from(tamano).ok())
        .map(|(p, t)| gib(p.saturating_mul(t)));
    let modelo = salida_de("sysctl", &["-n", "hw.model"])?;
    let chip = salida_de("sysctl", &["-n", "machdep.cpu.brand_string"])?;
    let macos = salida_de("sw_vers", &["-productVersion"])?;
    let mut m = Map::new();
    m.insert("modelo".to_owned(), modelo.map_or(Value::Null, Value::from));
    m.insert("chip".to_owned(), chip.map_or(Value::Null, Value::from));
    m.insert("ram_gib".to_owned(), opcional(ram));
    m.insert("macos".to_owned(), macos.map_or(Value::Null, Value::from));
    Ok(Value::Object(m))
}

/// `_motores`.
fn motores(rutas: &RutasBrida) -> Result<Value, Fallo> {
    let registro = catalogo::registro(rutas).map_err(|_| Fallo::Original)?;
    let mut lista = Vec::new();
    for (ident, meta) in &registro {
        let Value::Object(meta) = meta else {
            continue;
        };
        let mut fila = Map::new();
        fila.insert("ident".to_owned(), Value::from(ident.as_str()));
        fila.insert(
            "nombre".to_owned(),
            meta.get("nombre")
                .cloned()
                .unwrap_or_else(|| Value::from(ident.as_str())),
        );
        fila.insert(
            "instalado".to_owned(),
            Value::from(deteccion::instalado(rutas, &registro, ident)),
        );
        lista.push(Value::Object(fila));
    }
    Ok(Value::Array(lista))
}

/// Raíces vigentes (`_raices`): `(origen, error, valores)`.
type Vigentes = (&'static str, Option<String>, Raices);

/// Las cinco raíces, en el orden de `CLAVES_RAICES`.
type Raices = Vec<(String, String)>;

/// `detectar`: el Mac y el estado de las raíces. `Err(Original)` si el original tiene que
/// responder (un `raices.json` que solo Python sabe leer o con un mensaje que solo él da).
///
/// # Errors
///
/// [`Fallo::Excepcion`] donde el original lanza y [`Fallo::Original`] donde solo él responde igual.
pub fn detectar(
    rutas: &RutasBrida,
    entrada: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let yo = Asistente { rutas };
    let elegidas = match entrada.get("comprobaciones") {
        None => COMPROBACIONES.iter().map(|c| Value::from(*c)).collect(),
        Some(Value::Array(lista)) => {
            if lista.iter().any(|v| v.is_array() || v.is_object()) {
                return Err(Fallo::excepcion());
            }
            lista.clone()
        }
        Some(_) => Vec::new(),
    };
    let validas = matches!(entrada.get("comprobaciones"), None | Some(Value::Array(_)))
        && elegidas
            .iter()
            .all(|v| v.as_str().is_some_and(|c| COMPROBACIONES.contains(&c)));
    if !validas {
        return Ok(error(
            "entrada",
            &format!("comprobaciones admitidas: {}", COMPROBACIONES.join(", ")),
        ));
    }
    let incluye = |c: &str| elegidas.iter().any(|v| v.as_str() == Some(c));
    let biblioteca = match entrada.get("biblioteca") {
        None | Some(Value::Null) => None,
        Some(valor) => match rutas.normalizar_raiz("nvme", valor, Existencia::Diferir) {
            Ok(ruta) => Some(ruta),
            Err(mensaje) => return Ok(error("entrada", &mensaje)),
        },
    };
    exigir_raices_legibles(rutas)?;
    let actuales = vigentes(&yo)?;
    let declaradas: Vec<String> = rutas
        .leer_raices_config()
        .map_or_default(|cfg| cfg.keys().cloned().collect());
    let carpetas = yo.carpetas_ai()?;
    let (preseleccion, propuesta) = propuesta(&yo, &actuales, &carpetas, biblioteca, &declaradas)?;
    let mut salida = ok();
    salida.insert("comprobaciones".to_owned(), Value::Array(elegidas.clone()));
    let biblioteca_medida = valor_de(&propuesta, "nvme").to_owned();
    if incluye("mac") {
        salida.insert("mac".to_owned(), mac()?);
    }
    if incluye("raices") {
        let raices = seccion_raices(&yo, &actuales, &propuesta, preseleccion, &carpetas)?;
        salida.insert("raices".to_owned(), raices);
    }
    if incluye("disco") {
        let disco = yo
            .espacio(&biblioteca_medida)
            .campos()
            .into_iter()
            .filter(|(k, _)| *k != "libre_bytes")
            .map(|(k, v)| (k.to_owned(), v))
            .collect();
        salida.insert("disco".to_owned(), Value::Object(disco));
    }
    if incluye("motores") {
        salida.insert("motores".to_owned(), motores(rutas)?);
    }
    if incluye("modelos") {
        let hf_hub = valor_de(&actuales.2, "hf_hub").to_owned();
        let repositorios = if yo.accesible(&hf_hub) {
            std::fs::read_dir(&hf_hub).map_or(0, |entradas| {
                entradas
                    .flatten()
                    .filter(|e| e.file_name().to_string_lossy().starts_with("models--"))
                    .count()
            })
        } else {
            0
        };
        let mut modelos = Map::new();
        modelos.insert("repositorios".to_owned(), Value::from(repositorios));
        modelos.insert("carpeta".to_owned(), Value::from(hf_hub));
        salida.insert("modelos".to_owned(), Value::Object(modelos));
    }
    Ok(salida)
}

/// La sección `raices` de `detectar`.
fn seccion_raices(
    yo: &Asistente<'_>,
    actuales: &Vigentes,
    propuesta: &[(String, String)],
    preseleccion: &str,
    carpetas: &[String],
) -> Result<Value, Fallo> {
    let (origen, error_raices, valores) = actuales;
    let fichas = |lista: &[(String, String)]| -> Result<Value, Fallo> {
        lista
            .iter()
            .map(|(c, r)| yo.raiz(c, r))
            .collect::<Result<Vec<_>, _>>()
            .map(Value::Array)
    };
    let mut raices = Map::new();
    raices.insert("origen".to_owned(), Value::from(*origen));
    raices.insert(
        "error".to_owned(),
        error_raices.clone().map_or(Value::Null, Value::from),
    );
    raices.insert("actuales".to_owned(), fichas(valores)?);
    raices.insert("propuesta".to_owned(), fichas(propuesta)?);
    raices.insert("preseleccion".to_owned(), Value::from(preseleccion));
    raices.insert(
        "volumenes".to_owned(),
        Value::Array(carpetas.iter().map(|c| Value::from(c.as_str())).collect()),
    );
    raices.insert(
        "aviso_espacio_gib".to_owned(),
        Value::from(AVISO_ESPACIO_GIB),
    );
    Ok(Value::Object(raices))
}

/// Un `raices.json` que no es UTF-8 o un JSON que `serde_json` no lee: el mensaje de
/// `json.load` solo lo da el original.
fn exigir_raices_legibles(rutas: &RutasBrida) -> Result<(), Fallo> {
    match std::fs::read(rutas.raices_config()) {
        Ok(bytes) => {
            let texto = String::from_utf8(bytes).map_err(|_| Fallo::Original)?;
            match json_py::cargar(&texto) {
                Ok(Some(_)) => Ok(()),
                _ => Err(Fallo::Original),
            }
        }
        Err(_) => Ok(()),
    }
}

/// `_raices`: la configuración vigente, o la de por defecto con el error si no vale.
fn vigentes(yo: &Asistente<'_>) -> Result<Vigentes, Fallo> {
    let leida = yo.rutas.leer_raices_config();
    let resultado = match leida {
        Ok(cfg) => yo.valores(&cfg),
        Err(mensaje) => Err(Ok(mensaje)),
    };
    match resultado {
        Ok(valores) => {
            let origen = if posix::existe(yo.rutas.raices_config()) {
                "configuracion"
            } else {
                "predeterminado"
            };
            Ok((origen, None, valores))
        }
        Err(Ok(mensaje)) => {
            let valores = yo
                .valores(&Map::new())
                .map_err(|e| e.err().unwrap_or(Fallo::excepcion()))?;
            Ok(("invalido", Some(mensaje), valores))
        }
        Err(Err(fallo)) => Err(fallo),
    }
}

fn valor_de<'a>(lista: &'a [(String, String)], clave: &str) -> &'a str {
    lista
        .iter()
        .find(|(c, _)| c == clave)
        .map_or("", |(_, r)| r.as_str())
}

/// `_propuesta`: `(preseleccion, raíces)`.
fn propuesta(
    yo: &Asistente<'_>,
    actuales: &Vigentes,
    carpetas: &[String],
    biblioteca: Option<String>,
    declaradas: &[String],
) -> Result<(&'static str, Raices), Fallo> {
    let (origen_actual, _, valores) = actuales;
    let nvme_actual = valor_de(valores, "nvme").to_owned();
    let elegida = biblioteca.is_some();
    let (nvme, origen) = match biblioteca {
        Some(b) => (b, "elegida"),
        None if *origen_actual == "configuracion" => (nvme_actual.clone(), "actual"),
        None if carpetas.len() == 1 => (
            carpetas.first().cloned().unwrap_or_default(),
            "unico_volumen",
        ),
        None => (nvme_actual.clone(), "actual"),
    };
    let mut propuesta = valores.clone();
    if nvme != nvme_actual || elegida {
        let por_defecto = |clave: &str, base: &str| {
            yo.por_defecto(clave, base, Configurada::No)
                .map_err(|_| Fallo::excepcion())
        };
        let runtimes_previo = por_defecto("runtimes", &nvme_actual)?;
        let mut nuevos = Vec::new();
        for (clave, ruta) in &propuesta {
            let nueva = match clave.as_str() {
                "nvme" => nvme.clone(),
                "hf_hub" | "generaciones" if !declaradas.contains(clave) => {
                    por_defecto(clave, &nvme)?
                }
                "runtimes" if !declaradas.contains(clave) && *ruta == runtimes_previo => {
                    let nueva = por_defecto(clave, &nvme)?;
                    if yo.deja_motores_atras(ruta, &nueva) {
                        ruta.clone()
                    } else {
                        nueva
                    }
                }
                _ => ruta.clone(),
            };
            nuevos.push((clave.clone(), nueva));
        }
        propuesta = nuevos;
    }
    let normalizadas = propuesta
        .into_iter()
        .map(|(clave, ruta)| {
            yo.rutas
                .normalizar_raiz(&clave, &Value::from(ruta), Existencia::Diferir)
                .map(|r| (clave, r))
                .map_err(|_| Fallo::excepcion())
        })
        .collect::<Result<Vec<_>, _>>()?;
    Ok((origen, normalizadas))
}

/// `guardar`: valida cada raíz por separado y, si todas valen, escribe `raices.json` (con copia
/// de la anterior). `Err(Original)` fuera de una prueba aislada: ahí también se tocan
/// `almacenamiento.json`, `rutas.env` y «Acceso almacenamiento.app».
///
/// # Errors
///
/// [`Fallo::Original`] fuera de una prueba aislada o donde solo el original responde igual.
pub fn guardar(
    rutas: &RutasBrida,
    entrada: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    if !rutas.aislado() {
        return Err(Fallo::Original);
    }
    let yo = Asistente { rutas };
    if entrada.get("confirmado") != Some(&Value::Bool(true)) {
        return Ok(error(
            "confirmacion",
            "falta la confirmación del usuario; no se ha guardado nada",
        ));
    }
    let Some(Value::Object(elegidas)) = entrada.get("raices") else {
        return Ok(error_claves());
    };
    if elegidas.len() != CLAVES_RAICES.len()
        || !CLAVES_RAICES.iter().all(|c| elegidas.contains_key(*c))
    {
        return Ok(error_claves());
    }
    let mut textos = Vec::new();
    for clave in CLAVES_RAICES {
        let Some(texto) = elegidas.get(clave).and_then(Value::as_str) else {
            return Ok(error(
                "entrada",
                "cada raíz debe ser una ruta en texto; no se ha guardado nada",
            ));
        };
        textos.push((clave, texto));
    }
    for (clave, texto) in &textos {
        if let Some((codigo, mensaje)) = yo.problema_raiz(clave, texto)? {
            return Ok(error(&codigo, &mensaje));
        }
    }
    let mut limpias = Vec::new();
    for (clave, texto) in &textos {
        match rutas.normalizar_raiz(clave, &Value::from(*texto), Existencia::Exigir) {
            Ok(ruta) => limpias.push((*clave, ruta)),
            Err(mensaje) => {
                return Ok(error(
                    "ruta_invalida",
                    &format!("{mensaje}. No se ha guardado nada."),
                ));
            }
        }
    }
    let generaciones = valor_de_str(&limpias, "generaciones");
    let estado = valor_de_str(&limpias, "estado");
    if montajes::contiene(generaciones, estado) || montajes::contiene(estado, generaciones) {
        return Ok(error(
            "ruta_invalida",
            "La carpeta de estado no puede estar dentro de la de generaciones (ni al revés): se \
             mezclarían los datos de Brida con las salidas. No se ha guardado nada.",
        ));
    }
    let mut avisos = Vec::new();
    for (clave, ruta) in &limpias {
        if let Some(a) = aviso(clave, &yo.espacio(ruta), &yo.identidad(ruta)?) {
            avisos.push(fila_aviso(clave, a.texto(), mensaje_aviso(a)));
        }
    }
    let ruta_config = rutas.raices_config().to_owned();
    let creada = yo.crear_raiz_modelos(valor_de_str(&limpias, "nvme"));
    let Ok(respaldo) = creada.and_then(|()| escribir_raices(&ruta_config, &limpias)) else {
        return Ok(error(
            "guardar",
            "no se pudo escribir la configuración de la primera ejecución. No se ha guardado nada.",
        ));
    };
    for (clave, ruta) in &limpias {
        if !yo.sigue_conectada(ruta) {
            avisos.push(fila_aviso(clave, "desconectado", MENSAJE_DESCONECTADO));
        }
    }
    let mut salida = ok();
    salida.insert("guardado".to_owned(), Value::from(ruta_config));
    salida.insert("raices".to_owned(), objeto_raices(&limpias));
    salida.insert("avisos".to_owned(), Value::Array(avisos));
    salida.insert(
        "respaldo".to_owned(),
        respaldo.map_or(Value::Null, Value::from),
    );
    Ok(salida)
}

fn error_claves() -> Map<String, Value> {
    error(
        "entrada",
        &format!(
            "raices debe tener exactamente: {}",
            CLAVES_RAICES.join(", ")
        ),
    )
}

fn valor_de_str<'a>(lista: &'a [(&str, String)], clave: &str) -> &'a str {
    lista
        .iter()
        .find(|(c, _)| *c == clave)
        .map_or("", |(_, r)| r.as_str())
}

fn fila_aviso(clave: &str, aviso: &str, mensaje: &str) -> Value {
    let mut fila = Map::new();
    fila.insert("clave".to_owned(), Value::from(clave));
    fila.insert("aviso".to_owned(), Value::from(aviso));
    fila.insert("mensaje".to_owned(), Value::from(mensaje));
    Value::Object(fila)
}

fn objeto_raices(limpias: &[(&str, String)]) -> Value {
    Value::Object(
        limpias
            .iter()
            .map(|(c, r)| ((*c).to_owned(), Value::from(r.as_str())))
            .collect(),
    )
}

/// La carpeta de la biblioteca con su `models`, la copia fechada (`_respaldo`) y `raices.json` escrito de
/// forma atómica con modo 0600. Si la escritura falla se retira la copia: `Err(())`.
fn escribir_raices(ruta_config: &str, limpias: &[(&str, String)]) -> Result<Option<String>, ()> {
    let carpeta = posix::directorio(ruta_config);
    // Sin su carpeta, el almacén en el disco del Mac cuenta como desconectado y nada se descarga ni se instala.
    let respaldo = std::fs::create_dir_all(posix::unir(valor_de_str(limpias, "nvme"), &["models"]))
        .and_then(|()| std::fs::create_dir_all(&carpeta))
        .map_err(|_| ())
        .and_then(|()| respaldo(ruta_config));
    let respaldo = respaldo?;
    let contenido = format!(
        "{}\n",
        json_py::volcar_con_sangria(&objeto_raices(limpias), 2)
    );
    if crate::escribir_privado(std::path::Path::new(ruta_config), contenido.as_bytes()).is_err() {
        if let Some(nombre) = &respaldo {
            let _ = std::fs::remove_file(posix::unir(&carpeta, &[nombre]));
        }
        return Err(());
    }
    Ok(respaldo)
}

/// `_respaldo`: copia la configuración anterior a `<ruta>.bak-AAAAMMDD-HHMMSS[-n]`.
fn respaldo(ruta_config: &str) -> Result<Option<String>, ()> {
    if !std::fs::metadata(ruta_config).is_ok_and(|m| m.is_file()) {
        return Ok(None);
    }
    let fecha = jiff::ZonedDateTime::now()
        .strftime("%Y%m%d-%H%M%S")
        .to_string();
    let base = format!("{ruta_config}.bak-{fecha}");
    let mut destino = base.clone();
    let mut contador = 1_u32;
    while posix::existe_sin_seguir(&destino) {
        destino = format!("{base}-{contador}");
        contador += 1;
    }
    copiar_con_metadatos(ruta_config, &destino)?;
    Ok(Some(posix::nombre(&destino).to_owned()))
}

/// `shutil.copy2`: contenido, permisos y fechas. Un fallo lanza (`OSError`), como el original.
fn copiar_con_metadatos(origen: &str, destino: &str) -> Result<(), ()> {
    use std::os::unix::fs::PermissionsExt as _;
    std::fs::copy(origen, destino).map_err(|_| ())?;
    let datos = std::fs::metadata(origen).map_err(|_| ())?;
    std::fs::set_permissions(
        destino,
        std::fs::Permissions::from_mode(datos.mode() & 0o7777),
    )
    .map_err(|_| ())?;
    let archivo = std::fs::File::options()
        .write(true)
        .open(destino)
        .map_err(|_| ())?;
    let (Ok(acceso), Ok(cambio)) = (datos.accessed(), datos.modified()) else {
        return Ok(());
    };
    archivo
        .set_times(
            std::fs::FileTimes::new()
                .set_accessed(acceso)
                .set_modified(cambio),
        )
        .map_err(|_| ())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn identidad(tipo: &str) -> IdentidadRaiz {
        IdentidadRaiz {
            confianza: Confianza::Local,
            punto: None,
            volumen: None,
            tipo: tipo.to_owned(),
            declarado: false,
            motivo: None,
        }
    }

    fn espacio(libre_gib: u64) -> Espacio {
        Espacio {
            libre_bytes: Some(libre_gib << 30),
            total_bytes: Some(1 << 40),
            escribible: true,
            lento: false,
        }
    }

    fn lento(libre_gib: u64) -> Espacio {
        Espacio {
            lento: true,
            ..espacio(libre_gib)
        }
    }

    #[test]
    fn el_aviso_sigue_el_orden_red_lento_interno() {
        assert_eq!(
            aviso("nvme", &lento(5), &identidad("red")),
            Some(Aviso::Red)
        );
        assert_eq!(
            aviso("estado", &espacio(500), &identidad("red")),
            None,
            "el estado en red no avisa"
        );
        assert_eq!(
            aviso("runtimes", &lento(5), &identidad("red")),
            Some(Aviso::Lento)
        );
        assert_eq!(
            aviso("hf_hub", &espacio(19), &identidad("local")),
            Some(Aviso::Interno)
        );
        assert_eq!(
            aviso("hf_hub", &espacio(20), &identidad("local")),
            None,
            "20 GB ya no avisa"
        );
        assert_eq!(aviso("hf_hub", &espacio(5), &identidad("externo")), None);
        assert_eq!(
            aviso("hf_hub", &Espacio::VACIO, &identidad("local")),
            None,
            "sin medida no avisa"
        );
    }

    #[test]
    fn los_gib_redondean_como_python() {
        assert!((gib(1 << 30) - 1.0).abs() < f64::EPSILON);
        assert!(
            (gib((1 << 30) + (1 << 30) / 20) - 1.0).abs() < f64::EPSILON,
            "1,05 se queda en 1,0 (binario)"
        );
        assert!((gib(3 * (1 << 29)) - 1.5).abs() < f64::EPSILON);
        assert!((gib(0)).abs() < f64::EPSILON);
    }

    #[test]
    fn strip_quita_los_separadores_de_python() {
        assert_eq!(strip_py("\u{1c} a b\t\n\u{85}"), "a b");
    }

    #[test]
    fn uso_disco_de_la_raiz() {
        let (libre, total) = uso_disco("/").unwrap();
        assert!(total >= libre && total > 0);
        assert!(uso_disco("/no-existe-en-brida").is_none());
    }
}
