//! Inventario, salud y propiedad de los servicios externos (`gestor_modelos/servicios_externos.py`),
//! para el paso 2 de `modelos-vigilante`.
//!
//! Cada servicio del registro con `gestion: servicio` se clasifica como `sano`, `presente`,
//! `ausente` o `inaccesible`, y se dice qué cabría hacer. La sonda HTTP solo va a loopback, sin
//! proxy ni redirecciones; toda lectura de rutas va en un hilo con plazo, así que una raíz de red
//! colgada es `inaccesible` y nunca `ausente`. La propiedad se prueba con un agente launchd de Brida
//! o con el ejecutable bajo sus raíces, jamás con un campo. La reparación (`reparar`,
//! `plan_reparacion`) no tiene quien la llame fuera de las pruebas y no se porta.

mod plazo;
pub(crate) mod sonda;

use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value};

use crate::json_py::{texto_py as texto, verdadero};
use crate::montajes::{EstadoRuta, UltimoTramo, estado_ruta};
use crate::motores::{self, deteccion::ruta_registro};
use crate::{RutasBrida, posix};
use plazo::{Plazo, con_plazo};

/// `SONDA`: plazo de la sonda de salud.
const SONDA: Duration = Duration::from_secs(2);
/// `RUTA`: plazo de cada lectura de una ruta.
const RUTA: Duration = Duration::from_secs(2);
/// `SERVICIO`: plazo de cada servicio.
const SERVICIO: Duration = Duration::from_secs(5);
/// `TOTAL`: plazo de todo el inventario.
pub const TOTAL: Duration = Duration::from_secs(12);

/// Lo que dice una sonda de salud.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Salud {
    /// Responde a su comprobación.
    Sano,
    /// No responde (o responde sin salud).
    SinRespuesta,
    /// Su transporte no responde: no se puede saber.
    Inaccesible,
    /// No declara ni URL ni socket.
    SinSenal,
}

/// Sonda HTTP: `(url, plazo) -> salud`.
pub type FnSonda = Arc<dyn Fn(&str, Duration) -> Salud + Send + Sync>;
/// Estado de una ruta; `Err` con el nombre de la excepción del original.
pub type FnRuta = Arc<dyn Fn(&str) -> Result<EstadoRuta, &'static str> + Send + Sync>;
/// Conexión a un socket Unix.
pub type FnSocket = Arc<dyn Fn(&str) -> Salud + Send + Sync>;

/// Las dependencias de `DEPS`: sondas y raíces, reemplazables en pruebas.
#[derive(Clone)]
pub struct Deps {
    /// `sonda`.
    pub sonda: FnSonda,
    /// `ruta` (`estado_ruta`).
    pub ruta: FnRuta,
    /// `socket`.
    pub socket: FnSocket,
    /// `agentes`: carpeta de los agentes launchd; `None` es la de Brida.
    pub agentes: Option<String>,
    /// `raices`: raíces de instalación de Brida; `None` son `RUNTIMES_DEDICADOS` y `PRUEBA`.
    pub raices: Option<Vec<String>>,
}

impl std::fmt::Debug for Deps {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Deps")
            .field("agentes", &self.agentes)
            .field("raices", &self.raices)
            .finish_non_exhaustive()
    }
}

impl Deps {
    /// Las de verdad: HTTP a loopback, `estado_ruta` sin entrar en montajes caídos y sockets.
    pub fn reales(rutas: &RutasBrida) -> Self {
        let home = rutas.entorno().home_para_expandir().to_owned();
        let cwd = rutas.entorno().cwd().to_owned();
        Self {
            sonda: Arc::new(|url: &str, plazo: Duration| {
                let url = url.to_owned();
                match con_plazo(format!("_http\0{url}"), plazo, move || {
                    sonda::http(&url, plazo)
                }) {
                    Plazo::Termino(Ok(salud)) => salud,
                    _ => Salud::Inaccesible,
                }
            }),
            ruta: Arc::new(move |ruta: &str| {
                // `os.lstat` no admite NUL: `ValueError`.
                if ruta.contains('\0') {
                    return Err("ValueError");
                }
                Ok(estado_ruta(ruta, UltimoTramo::Seguir, &home, &cwd))
            }),
            socket: Arc::new(|ruta: &str| {
                let ruta = ruta.to_owned();
                match con_plazo(format!("_unix\0{ruta}"), RUTA, move || sonda::unix(&ruta)) {
                    Plazo::Termino(salud) => salud,
                    _ => Salud::Inaccesible,
                }
            }),
            agentes: None,
            raices: None,
        }
    }
}

/// El error de [`inventariar`]: solo puede fallar la lectura del registro de motores.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ErrorInventario {
    tipo: &'static str,
    mensaje: String,
}

impl ErrorInventario {
    /// Nombre de la excepción que lanza el original (`type(error).__name__`).
    pub const fn tipo(&self) -> &'static str {
        self.tipo
    }

    /// Causa legible.
    pub fn mensaje(&self) -> &str {
        &self.mensaje
    }
}

impl std::fmt::Display for ErrorInventario {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.tipo, self.mensaje)
    }
}

impl std::error::Error for ErrorInventario {}

/// La excepción con la que `motores.registro()` habría fallado al leer `motores.json`.
fn error_registro(rutas: &RutasBrida, mensaje: String) -> ErrorInventario {
    let ruta = motores::catalogo::ruta_registro_json(rutas);
    let tipo = match std::fs::read(&ruta) {
        Err(e) => match e.kind() {
            std::io::ErrorKind::NotFound => "FileNotFoundError",
            std::io::ErrorKind::PermissionDenied => "PermissionError",
            std::io::ErrorKind::IsADirectory => "IsADirectoryError",
            _ => "OSError",
        },
        Ok(bytes) => match String::from_utf8(bytes) {
            Err(_) => "UnicodeDecodeError",
            Ok(texto) => match serde_json::from_str::<Value>(&texto) {
                Err(_) => "JSONDecodeError",
                Ok(Value::Object(_)) => "RuntimeError",
                Ok(_) => "AttributeError",
            },
        },
    };
    ErrorInventario { tipo, mensaje }
}

/// `_ruta(valor)`: la ruta del registro expandida, o `None` si el valor es falso.
fn ruta_de(rutas: &RutasBrida, valor: Option<&Value>) -> Option<String> {
    let valor = valor.filter(|v| verdadero(Some(v)))?;
    Some(ruta_registro(rutas, &texto(valor))).filter(|r| !r.is_empty())
}

/// `_servicio(spec)`.
fn servicio(spec: &Map<String, Value>) -> Option<&Map<String, Value>> {
    spec.get("servicio").and_then(Value::as_object)
}

/// `servicio.get(clave)`.
fn de_servicio<'a>(spec: &'a Map<String, Value>, clave: &str) -> Option<&'a Value> {
    servicio(spec).and_then(|s| s.get(clave))
}

/// `_dentro(ruta, raiz)` con `abspath`.
fn dentro(ruta: &str, raiz: &str, cwd: &str) -> bool {
    let ruta = posix::absoluta(ruta, cwd);
    let base = posix::absoluta(raiz, cwd);
    ruta == base || ruta.starts_with(&format!("{base}/"))
}

/// Lo que comparten las funciones de un servicio.
struct Contexto {
    rutas: RutasBrida,
    deps: Deps,
}

impl Contexto {
    fn cwd(&self) -> &str {
        self.rutas.entorno().cwd()
    }

    /// `_con_estado(ruta, deps)`: si el hilo no termina o falla, es inaccesible y nunca falta.
    fn con_estado(&self, ruta: &str) -> EstadoRuta {
        let funcion = Arc::clone(&self.deps.ruta);
        let propia = ruta.to_owned();
        match con_plazo(format!("estado_ruta\0{ruta}"), RUTA, move || {
            funcion(&propia)
        }) {
            Plazo::Termino(Ok(estado)) => estado,
            _ => EstadoRuta::Inaccesible,
        }
    }

    /// `_artefacto(spec, deps)`.
    fn artefacto(&self, spec: &Map<String, Value>) -> Option<&'static str> {
        let declaradas: Vec<String> = [spec.get("binario"), spec.get("principal")]
            .into_iter()
            .filter_map(|v| ruta_de(&self.rutas, v))
            .collect();
        if declaradas.is_empty() {
            return None;
        }
        let vistos: Vec<EstadoRuta> = declaradas.iter().map(|r| self.con_estado(r)).collect();
        Some(if vistos.contains(&EstadoRuta::Inaccesible) {
            "inaccesible"
        } else if vistos.iter().all(|v| *v == EstadoRuta::Falta) {
            "ausente"
        } else {
            "presente"
        })
    }

    /// `_salud(spec, deps)`.
    fn salud(&self, spec: &Map<String, Value>) -> Salud {
        let url = de_servicio(spec, "url").filter(|v| verdadero(Some(v)));
        let base = url.map_or_else(String::new, texto);
        let base = base.trim_end_matches('/');
        if !base.is_empty() {
            let mut salud = de_servicio(spec, "salud")
                .filter(|v| verdadero(Some(v)))
                .map_or_else(|| "/health".to_owned(), texto);
            if salud.contains("://") || salud.starts_with("//") {
                // Una salud absoluta no puede cambiar de anfitrión.
                "/health".clone_into(&mut salud);
            }
            let destino = format!("{base}/{}", salud.trim_start_matches('/'));
            return (self.deps.sonda)(&destino, SONDA);
        }
        let Some(declarado) = de_servicio(spec, "socket").filter(|v| verdadero(Some(v))) else {
            return Salud::SinSenal;
        };
        let ruta = self.rutas.entorno().expandir(&texto(declarado));
        match self.con_estado(&ruta) {
            EstadoRuta::Inaccesible => Salud::Inaccesible,
            EstadoRuta::Falta => Salud::SinRespuesta,
            _ => (self.deps.socket)(&ruta),
        }
    }

    /// `propiedad(spec, deps)`: `("brida"|"externo", motivo)`; `Err` con la excepción del original.
    fn propiedad(&self, spec: &Map<String, Value>) -> Result<(&'static str, String), &'static str> {
        let ejecutable = ruta_de(&self.rutas, spec.get("binario"))
            .or_else(|| ruta_de(&self.rutas, spec.get("principal")));
        if let Some(etiqueta) = spec
            .get("etiqueta")
            .and_then(Value::as_str)
            .filter(|e| !e.is_empty())
        {
            let carpeta = self
                .deps
                .agentes
                .clone()
                .filter(|a| !a.is_empty())
                .unwrap_or_else(|| self.rutas.agentes());
            // `os.path.join`: una etiqueta absoluta descarta la carpeta (el registro es de Brida).
            let plist = posix::unir(&carpeta, &[&format!("{etiqueta}.plist")]);
            let programa = if !plist.contains('\0') && posix::es_archivo(&plist) {
                self.programa(&plist)?
            } else {
                None
            };
            if let (Some(programa), Some(ejecutable)) = (programa, ejecutable.as_deref())
                && programa == posix::absoluta(ejecutable, self.cwd())
            {
                return Ok((
                    "brida",
                    format!("su agente launchd ({etiqueta}) lanza ese ejecutable"),
                ));
            }
        }
        let raices = self.deps.raices.clone().unwrap_or_else(|| {
            [Some(self.rutas.runtimes_dedicados()), self.rutas.prueba()]
                .into_iter()
                .flatten()
                .map(str::to_owned)
                .collect()
        });
        if let Some(ejecutable) = &ejecutable
            && raices
                .iter()
                .any(|raiz| !raiz.is_empty() && dentro(ejecutable, raiz, self.cwd()))
        {
            return Ok((
                "brida",
                "su ejecutable vive bajo una raíz de instalación de Brida".to_owned(),
            ));
        }
        Ok((
            "externo",
            "sin agente de Brida ni ejecutable bajo sus raíces".to_owned(),
        ))
    }

    /// `_programa(plist)`: el ejecutable que lanza (`Program` o el primero de
    /// `ProgramArguments`), con las excepciones que `plistlib` y los índices dejan escapar.
    fn programa(&self, plist: &str) -> Result<Option<String>, &'static str> {
        let Ok(bytes) = std::fs::read(plist) else {
            return Ok(None);
        };
        let es_xml = [&b"<?xml"[..], b"<plist"].iter().any(|p| {
            bytes.starts_with(p)
                || bytes
                    .strip_prefix(b"\xef\xbb\xbf")
                    .is_some_and(|b| b.starts_with(p))
        });
        let datos = match plist::Value::from_reader(std::io::Cursor::new(&bytes)) {
            Ok(datos) => datos,
            // `plistlib` deja escapar el `ExpatError` de un XML roto (un XML bien formado
            // pero que no es un plist también sale así aquí).
            Err(_) if es_xml => return Err("ExpatError"),
            Err(_) => return Ok(None),
        };
        let plist::Value::Dictionary(datos) = datos else {
            return Err("AttributeError");
        };
        let elegido = match datos.get("Program") {
            Some(p) if plist_verdadero(p) => Some(p.clone()),
            _ => primero(datos.get("ProgramArguments"))?,
        };
        Ok(match elegido {
            Some(plist::Value::String(programa)) => Some(posix::absoluta(
                &self.rutas.entorno().expandir(&programa),
                self.cwd(),
            )),
            _ => None,
        })
    }

    /// `estado_servicio(ident, spec, deps)`.
    fn estado_servicio(
        &self,
        ident: &str,
        spec: &Map<String, Value>,
    ) -> Result<Map<String, Value>, &'static str> {
        let (estado, motivo) = clasificar(self.artefacto(spec), self.salud(spec));
        let (propietario, prueba) = self.propiedad(spec)?;
        let puede = propietario == "brida"
            && matches!(estado, "ausente" | "presente")
            && spec.get("receta").is_some_and(Value::is_object)
            && credencial_ok(spec);
        let instruccion = if propietario != "brida" {
            let arranque = de_servicio(spec, "arranque")
                .filter(|v| verdadero(Some(v)))
                .map_or_else(
                    || "Ábrelo o instálalo con su propio mantenedor.".to_owned(),
                    texto,
                );
            Value::from(format!(
                "Servicio externo: no lo gestiona Brida. {arranque}"
            ))
        } else if estado == "inaccesible" {
            Value::from("Brida lo posee, pero su raíz no responde: no se repara hasta que vuelva.")
        } else if puede {
            Value::Null
        } else {
            Value::from("Brida lo posee pero no puede repararlo: falta receta o credencial.")
        };
        let mut salida = Map::new();
        salida.insert("id".to_owned(), Value::from(ident));
        salida.insert("estado".to_owned(), Value::from(estado));
        salida.insert("motivo".to_owned(), Value::from(motivo));
        salida.insert("propietario".to_owned(), Value::from(propietario));
        salida.insert("propiedad".to_owned(), Value::from(prueba));
        salida.insert("puede_reparar".to_owned(), Value::from(puede));
        salida.insert("instruccion".to_owned(), instruccion);
        salida.insert("identidad".to_owned(), self.identidad(spec));
        Ok(salida)
    }

    /// `identidad`: la primera verdadera de principal, binario, url, socket o mcp (o la última,
    /// tal cual), abreviada con `~` si cuelga de la carpeta de la cuenta.
    fn identidad(&self, spec: &Map<String, Value>) -> Value {
        let valor = ruta_de(&self.rutas, spec.get("principal"))
            .or_else(|| ruta_de(&self.rutas, spec.get("binario")))
            .map(Value::from)
            .or_else(|| {
                ["url", "socket"]
                    .iter()
                    .filter_map(|c| de_servicio(spec, c))
                    .find(|v| verdadero(Some(v)))
                    .cloned()
            })
            .unwrap_or_else(|| de_servicio(spec, "mcp").cloned().unwrap_or(Value::Null));
        let home = self.rutas.home();
        match valor {
            Value::String(ruta) if dentro(&ruta, home, self.cwd()) => {
                // `identidad[len(H):]`: el corte cuenta caracteres, no bytes.
                let cola: String = ruta.chars().skip(home.chars().count()).collect();
                Value::from(format!("~{cola}"))
            }
            otro => otro,
        }
    }
}

/// `ProgramArguments[0]` con las reglas de Python: una lista da su primer elemento, un texto su
/// primer carácter, un diccionario `KeyError`; un número, booleano o fecha, `TypeError`.
fn primero(argumentos: Option<&plist::Value>) -> Result<Option<plist::Value>, &'static str> {
    let Some(argumentos) = argumentos.filter(|a| plist_verdadero(a)) else {
        return Ok(None);
    };
    match argumentos {
        plist::Value::Array(lista) => Ok(lista.first().cloned()),
        plist::Value::String(texto) => Ok(texto
            .chars()
            .next()
            .map(|c| plist::Value::String(c.to_string()))),
        plist::Value::Dictionary(_) => Err("KeyError"),
        plist::Value::Data(_) => Ok(None),
        _ => Err("TypeError"),
    }
}

/// `bool(valor)` de Python sobre un valor de `plistlib`.
fn plist_verdadero(valor: &plist::Value) -> bool {
    match valor {
        plist::Value::Array(a) => !a.is_empty(),
        plist::Value::Dictionary(d) => !d.is_empty(),
        plist::Value::Boolean(b) => *b,
        plist::Value::Data(d) => !d.is_empty(),
        plist::Value::Real(r) => r.classify() != std::num::FpCategory::Zero,
        plist::Value::Integer(i) => i.as_signed().is_none_or(|n| n != 0),
        plist::Value::String(s) => !s.is_empty(),
        _ => true,
    }
}

/// `_credencial_ok(spec)`.
fn credencial_ok(spec: &Map<String, Value>) -> bool {
    let Some(requisito) = spec.get("credencial").filter(|v| verdadero(Some(v))) else {
        return true;
    };
    let requisito = match requisito {
        Value::Object(o) => o
            .get("variable")
            .filter(|v| verdadero(Some(v)))
            .or_else(|| o.get("env")),
        otro => Some(otro),
    };
    let Some(nombre) = requisito.and_then(Value::as_str).filter(|n| !n.is_empty()) else {
        return false;
    };
    !nombre.contains(['=', '\0']) && std::env::var_os(nombre).is_some_and(|v| !v.is_empty())
}

/// `_clasificar(artefacto, salud)`.
fn clasificar(artefacto: Option<&str>, salud: Salud) -> (&'static str, &'static str) {
    if artefacto == Some("inaccesible") || salud == Salud::Inaccesible {
        return (
            "inaccesible",
            "su raíz o su salud no responden; no se da por ausente",
        );
    }
    if salud == Salud::Sano {
        return ("sano", "responde a su comprobación de salud");
    }
    if artefacto == Some("ausente") {
        return (
            "ausente",
            "no se encuentra su artefacto y su salud no lo acredita",
        );
    }
    (
        "presente",
        if artefacto.is_some() {
            "su identidad existe pero no responde ahora"
        } else {
            "no responde ahora y no hay artefacto que verificar"
        },
    )
}

/// `_no_evaluado(ident, estado, motivo)`.
fn no_evaluado(ident: &str, estado: &str, motivo: String) -> Map<String, Value> {
    let mut salida = Map::new();
    salida.insert("id".to_owned(), Value::from(ident));
    salida.insert("estado".to_owned(), Value::from(estado));
    salida.insert("motivo".to_owned(), Value::from(motivo));
    salida.insert("propietario".to_owned(), Value::from("desconocido"));
    salida.insert("propiedad".to_owned(), Value::Null);
    salida.insert("puede_reparar".to_owned(), Value::from(false));
    salida.insert("instruccion".to_owned(), Value::Null);
    salida.insert("identidad".to_owned(), Value::Null);
    salida
}

/// `inventariar(registro, deps, plazo_total)`: estado de cada servicio con plazo por servicio y
/// global; una entrada malformada no tumba las demás. Sin `registro` lee el de motores.
///
/// # Errors
///
/// Solo si hace falta leer el registro de motores y no se puede: [`ErrorInventario::tipo`] da la
/// excepción que habría lanzado el original.
pub fn inventariar(
    rutas: &RutasBrida,
    registro: Option<Map<String, Value>>,
    deps: &Deps,
    plazo_total: Duration,
) -> Result<Map<String, Value>, ErrorInventario> {
    let registro = match registro {
        Some(r) => r,
        None => {
            motores::registro(rutas).map_err(|e| error_registro(rutas, e.mensaje().to_owned()))?
        }
    };
    let contexto = Arc::new(Contexto {
        rutas: rutas.clone(),
        deps: deps.clone(),
    });
    let fin = Instant::now() + plazo_total;
    let mut entradas: Vec<(String, Map<String, Value>)> = registro
        .into_iter()
        .filter_map(|(ident, spec)| match spec {
            Value::Object(spec)
                if spec.get("gestion").and_then(Value::as_str) == Some("servicio") =>
            {
                Some((ident, spec))
            }
            _ => None,
        })
        .collect();
    entradas.sort_by(|a, b| a.0.cmp(&b.0));
    let mut servicios = Vec::with_capacity(entradas.len());
    for (ident, spec) in entradas {
        let restante = SERVICIO.min(fin.saturating_duration_since(Instant::now()));
        if restante.is_zero() {
            servicios.push(no_evaluado(
                &ident,
                "desconocido",
                "se agotó el plazo global del inventario".to_owned(),
            ));
            continue;
        }
        let ctx = Arc::clone(&contexto);
        let id = ident.clone();
        let resultado = con_plazo(format!("servicio\0{ident}"), restante, move || {
            ctx.estado_servicio(&id, &spec)
        });
        servicios.push(match resultado {
            Plazo::Termino(Ok(estado)) => estado,
            Plazo::Termino(Err(tipo)) => no_evaluado(
                &ident,
                "inaccesible",
                format!("entrada no evaluable: {tipo}"),
            ),
            Plazo::Fallo => no_evaluado(
                &ident,
                "inaccesible",
                "entrada no evaluable: Exception".to_owned(),
            ),
            Plazo::Colgado => no_evaluado(
                &ident,
                "desconocido",
                "no respondió dentro del plazo".to_owned(),
            ),
        });
    }
    let mut resumen = Map::new();
    for estado in ["sano", "presente", "ausente", "inaccesible", "desconocido"] {
        let cuenta = servicios
            .iter()
            .filter(|s| s.get("estado").and_then(Value::as_str) == Some(estado))
            .count();
        resumen.insert(estado.to_owned(), Value::from(cuenta));
    }
    let brida = servicios
        .iter()
        .filter(|s| s.get("propietario").and_then(Value::as_str) == Some("brida"))
        .count();
    resumen.insert("brida".to_owned(), Value::from(brida));
    let capturado = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    let mut salida = Map::new();
    salida.insert("version".to_owned(), Value::from(1));
    salida.insert("capturado".to_owned(), Value::from(capturado));
    salida.insert(
        "servicios".to_owned(),
        Value::Array(servicios.into_iter().map(Value::Object).collect()),
    );
    salida.insert("resumen".to_owned(), Value::Object(resumen));
    Ok(salida)
}
