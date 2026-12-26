//! `programar-modelos`: deja el perfil «programar» de Hermes apuntando a su gestor (`mcode-servidor
//! --instancia programar`), con los modelos del catálogo común y la ventana de cada uno. Lee y escribe
//! por el lanzador oficial (`~/.local/bin/hermes config …`).
//!
//! Se declina, antes de escribir nada, donde el original saltaría con su traceback o con un mensaje
//! que solo él sabe componer: una salida de Hermes o un catálogo que no son JSON (o que solo lee
//! Python), o que no son UTF-8; un catálogo, una entrada o un valor de la config con una forma con la
//! que el original lanza; una `base_url` que `urlparse` trata con reglas propias (corchetes, espacios,
//! caracteres de control o no ASCII) o con un puerto que no convierte; y la guarda de uso
//! (`harness_mantenimiento`) que no está donde el original la importa.

use std::collections::BTreeSet;
use std::io::Write as _;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::Duration;

use brida_nucleo::Entorno;
use brida_nucleo::json_py::{self, verdadero};
use brida_nucleo::puertos_gestores;
use serde_json::{Map, Value, json};

use crate::argparse::{Analizador, Opcion, Tipo};
use crate::harness::{Aplazamiento, en_uso};
use crate::{FilaDerivable, lectura, modelos_harness_extra, paquete, py};

const NOMBRE: &str = "programar-modelos";
const PROVEEDOR: &str = "local-llamacpp";
/// El puerto de la pila de la que se clonó el perfil.
const PUERTO_ANTIGUO: u16 = 8770;
const ESPERA: Duration = Duration::from_secs(120);
/// Cuánto del final de la salida de Hermes se muestra al fallar una lectura y una escritura.
const COLA_LECTURA: usize = 200;
const COLA_ESCRITURA: usize = 300;
/// El puerto de fábrica de su gestor.
const DE_FABRICA: u16 = 8796;
/// El modelo local en uso sigue apuntando al puerto de antes, o no se puede saber.
pub(crate) const RC_SIN_DIRECCION: u8 = 74;
/// El puerto está puesto; lo demás espera a que Hermes se cierre.
pub(crate) const RC_APLAZADA: u8 = 75;

const ARGUMENTOS: Analizador = Analizador {
    programa: NOMBRE,
    descripcion: "Revisa o actualiza la configuración de modelos locales de Programar.",
    opciones: &[Opcion {
        nombre: "--ver",
        ayuda: "Mostrar ajustes pendientes sin modificar la configuración",
        tipo: Tipo::Bandera,
    }],
};

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

/// Un ajuste del perfil: `config set clave valor` o `config unset clave`.
enum Ajuste {
    Poner(String, Value),
    Quitar(String),
}

impl Ajuste {
    fn accion(&self) -> &'static str {
        match self {
            Self::Poner(..) => "set",
            Self::Quitar(_) => "unset",
        }
    }

    fn clave(&self) -> &str {
        match self {
            Self::Poner(clave, _) | Self::Quitar(clave) => clave,
        }
    }

    /// La dirección del gestor: se pone aunque Hermes esté abierto, porque la de antes es de otro.
    fn es_direccion(&self) -> bool {
        self.clave().ends_with(".base_url")
    }
}

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    // `programar-modelos help` imprime la ayuda antes que `argparse` mire nada.
    if argumentos == ["help"] {
        let _ = write!(std::io::stdout().lock(), "{}", ARGUMENTOS.ayuda());
        return Some(ExitCode::SUCCESS);
    }
    let ver = match ARGUMENTOS.analiza(argumentos) {
        Ok(analisis) => analisis.bandera("--ver"),
        Err(codigo) => return Some(codigo),
    };
    let entorno = Entorno::del_proceso().ok()?;
    let home = entorno.expandir("~");
    let perfil = match std::env::var("PROGRAMAR_PERFIL") {
        Ok(perfil) => perfil,
        Err(std::env::VarError::NotPresent) => format!("{home}/.hermes/profiles/programar"),
        Err(std::env::VarError::NotUnicode(_)) => return None,
    };
    let hermes = Hermes {
        programa: format!("{home}/.local/bin/hermes"),
        perfil: perfil.clone(),
    };
    let casa = Path::new(&home);
    let leido = hermes
        .leer("model")
        .and_then(|modelo| Ok((modelo, hermes.leer("custom_providers")?)));
    let (modelo, proveedores) = match leido {
        Ok(leido) => leido,
        Err(Lectura::Declina) => return None,
        Err(Lectura::Falla(motivo)) => {
            sin_leer(&motivo);
            let mudado = puertos_gestores::puerto(casa, "programar") != DE_FABRICA;
            return Some(if mudado && !ver {
                ExitCode::from(RC_SIN_DIRECCION)
            } else {
                ExitCode::FAILURE
            });
        }
    };
    let direccion = Direccion {
        url: puertos_gestores::url(casa, "programar"),
        suyos: puertos_gestores::suyos(casa, "programar"),
    };
    // La dirección va antes de mirar el catálogo: no depende de él.
    let mut direcciones = cambios(&modelo, &proveedores, &Map::new(), &direccion)?;
    direcciones.retain(|a| !ver && a.es_direccion());
    let Some(mut fallos) = hermes.pone_direcciones(&direcciones) else {
        return Some(ExitCode::from(RC_SIN_DIRECCION));
    };
    let catalogo = match leer_catalogo(&format!("{home}/.minimax/modelos-locales.json")) {
        Ok(catalogo) => catalogo,
        Err(Lectura::Declina) => return None,
        Err(Lectura::Falla(motivo)) => {
            sin_leer(&motivo);
            return Some(ExitCode::FAILURE);
        }
    };
    let pendientes = cambios(&modelo, &proveedores, &catalogo, &direccion)?;
    if ver {
        ensena(&pendientes);
        return Some(ExitCode::SUCCESS);
    }
    if pendientes.is_empty() {
        return Some(ExitCode::SUCCESS);
    }
    let resto: Vec<&Ajuste> = pendientes.iter().filter(|a| !a.es_direccion()).collect();
    // `from harness_mantenimiento import en_uso`: sin el módulo, el original prueba un respaldo que no
    // existe y lo dice con su ruta; esa salida es suya.
    if !resto.is_empty() && !guarda_visible(&entorno) {
        return None;
    }
    if !resto.is_empty() && hermes_abierto() {
        return Some(aplazada("Hermes en uso; actualización aplazada"));
    }
    for ajuste in resto {
        if hermes_abierto() {
            return Some(aplazada(
                "Hermes empezó a usarse; actualización interrumpida",
            ));
        }
        fallos += usize::from(!hermes.pone(ajuste));
    }
    if fallos > 0 {
        return Some(ExitCode::FAILURE);
    }
    let config = format!("{perfil}/config.yaml").replace(&home, "~");
    let _ = writeln!(
        std::io::stdout().lock(),
        "{NOMBRE}: {} ajuste(s) en {config}",
        pendientes.len()
    );
    Some(ExitCode::SUCCESS)
}

/// `--ver`: una línea por ajuste pendiente.
fn ensena(pendientes: &[Ajuste]) {
    let mut salida = std::io::stdout().lock();
    for ajuste in pendientes {
        let valor = match ajuste {
            Ajuste::Poner(_, valor) => json_py::volcar(valor),
            Ajuste::Quitar(_) => String::new(),
        };
        let _ = writeln!(salida, "{} {} {valor}", ajuste.accion(), ajuste.clave());
    }
}

fn sin_leer(motivo: &str) {
    let _ = writeln!(
        std::io::stderr().lock(),
        "{NOMBRE}: no pude leer la config o el catálogo: {motivo}"
    );
}

fn hermes_abierto() -> bool {
    en_uso("hermes", Aplazamiento::HastaEsperaMaxima)
}

fn aplazada(motivo: &str) -> ExitCode {
    let _ = writeln!(std::io::stderr().lock(), "{NOMBRE}: {motivo}");
    ExitCode::from(RC_APLAZADA)
}

/// Por qué no se pudo leer: el error que el original recoge en su `except` (con su texto), o algo
/// con lo que salta o que redacta con reglas propias (y entonces se declina).
enum Lectura {
    Falla(String),
    Declina,
}

/// El lanzador oficial de Hermes con `HERMES_HOME` en el perfil.
struct Hermes {
    programa: String,
    perfil: String,
}

/// Lo que devolvió un `hermes config …` con `text=True`: sus salidas en UTF-8 estricto y con los
/// saltos de línea universales. `None` si alguna no es UTF-8 (el original lanza al decodificarla).
struct Respuesta {
    exito: bool,
    stdout: String,
    stderr: String,
}

impl Respuesta {
    /// `(r.stderr or r.stdout).strip()[-n:]`.
    fn motivo(&self, n: usize) -> String {
        let texto = if self.stderr.is_empty() {
            &self.stdout
        } else {
            &self.stderr
        };
        let limpio = texto.trim_matches(py::espacio);
        let sobran = limpio.chars().count().saturating_sub(n);
        limpio.chars().skip(sobran).collect()
    }
}

/// El texto de una salida como lo da `text=True`, o `None` si no es UTF-8.
fn texto(bytes: Vec<u8>) -> Option<String> {
    let texto = String::from_utf8(bytes).ok()?;
    Some(if texto.contains('\r') {
        texto.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        texto
    })
}

impl Hermes {
    /// `Ok(None)` si una salida no es UTF-8; `Err(Some(motivo))` si no arranca (el `OSError` del
    /// original) y `Err(None)` si se agota el plazo (su `TimeoutExpired`, que no recoge).
    fn correr(&self, args: &[&str]) -> Result<Option<Respuesta>, Option<String>> {
        let mut orden = Command::new(&self.programa);
        orden.args(args).env("HERMES_HOME", &self.perfil);
        match brida_nucleo::con_espera(&mut orden, ESPERA) {
            Ok(salida) => {
                Ok(texto(salida.stdout)
                    .zip(texto(salida.stderr))
                    .map(|(stdout, stderr)| Respuesta {
                        exito: salida.codigo == Some(0),
                        stdout,
                        stderr,
                    }))
            }
            Err(brida_nucleo::Error::Io { causa, .. })
                if causa.kind() != std::io::ErrorKind::TimedOut =>
            {
                Err(Some(lectura::error_so(&causa, Path::new(&self.programa))))
            }
            Err(_) => Err(None),
        }
    }

    /// `leer(clave, entorno)`: `hermes config get --json clave`, como JSON.
    fn leer(&self, clave: &str) -> Result<Value, Lectura> {
        let respuesta = match self.correr(&["config", "get", "--json", clave]) {
            Ok(Some(respuesta)) => respuesta,
            Ok(None) | Err(None) => return Err(Lectura::Declina),
            Err(Some(motivo)) => return Err(Lectura::Falla(motivo)),
        };
        if !respuesta.exito {
            return Err(Lectura::Falla(format!(
                "`hermes config get {clave}` falla: {}",
                respuesta.motivo(COLA_LECTURA)
            )));
        }
        let limpio = respuesta.stdout.trim_matches(py::espacio);
        let json = if limpio.is_empty() { "null" } else { limpio };
        json_py::cargar(json).ok().flatten().ok_or(Lectura::Declina)
    }

    /// `escribir(accion, clave, valor)`: lo escribe y, si no puede, dice por qué.
    fn pone(&self, ajuste: &Ajuste) -> bool {
        let Err(motivo) = self.escribir(ajuste) else {
            return true;
        };
        let _ = writeln!(
            std::io::stderr().lock(),
            "{NOMBRE}: falló `config {} {}`: {motivo}",
            ajuste.accion(),
            ajuste.clave()
        );
        false
    }

    /// Cuántas no ha podido poner; `None` si entre ellas está la del modelo en uso.
    fn pone_direcciones(&self, direcciones: &[Ajuste]) -> Option<usize> {
        let mut fallos = 0;
        for ajuste in direcciones {
            if !self.pone(ajuste) {
                if ajuste.clave() == "model.base_url" {
                    return None;
                }
                fallos += 1;
            }
        }
        Some(fallos)
    }

    /// `config set clave valor` o `config unset clave`; el motivo si Hermes no lo acepta.
    fn escribir(&self, ajuste: &Ajuste) -> Result<(), String> {
        let valor = match ajuste {
            // Un texto va tal cual; lo demás, con el `json.dumps` por defecto (ASCII).
            Ajuste::Poner(_, Value::String(texto)) => Some(texto.clone()),
            Ajuste::Poner(_, valor) => Some(json_py::a_ascii(&json_py::volcar(valor))),
            Ajuste::Quitar(_) => None,
        };
        let mut args = vec!["config", ajuste.accion(), ajuste.clave()];
        args.extend(valor.as_deref());
        // Ya hubo escrituras: lo que en el original es un traceback (no arranca, plazo agotado o una
        // salida que no es UTF-8) cuenta aquí como un ajuste fallido.
        match self.correr(&args) {
            Ok(Some(respuesta)) if respuesta.exito => Ok(()),
            Ok(Some(respuesta)) => Err(respuesta.motivo(COLA_ESCRITURA)),
            Ok(None) => Err("la salida de Hermes no es UTF-8".to_owned()),
            Err(Some(motivo)) => Err(motivo),
            Err(None) => Err(format!("no terminó en {} s", ESPERA.as_secs())),
        }
    }
}

/// `json.load(open(CATALOGO))` y `.get("modelos", catalogo)`.
fn leer_catalogo(ruta: &str) -> Result<Map<String, Value>, Lectura> {
    let bytes =
        std::fs::read(ruta).map_err(|e| Lectura::Falla(lectura::error_so(&e, Path::new(ruta))))?;
    let texto = String::from_utf8(bytes).map_err(|_| Lectura::Declina)?;
    let documento = json_py::cargar(&texto)
        .ok()
        .flatten()
        .ok_or(Lectura::Declina)?;
    let Value::Object(mut raiz) = documento else {
        return Err(Lectura::Declina);
    };
    match raiz.shift_remove("modelos") {
        None => Ok(raiz),
        Some(Value::Object(modelos)) => Ok(modelos),
        Some(_) => Err(Lectura::Declina),
    }
}

/// La dirección del gestor y los puertos que Brida puede haber dejado escritos en el perfil.
struct Direccion {
    url: String,
    suyos: BTreeSet<u16>,
}

/// `cambios(cfg, catalogo)`: los ajustes pendientes, o `None` donde el original lanzaría.
fn cambios(
    modelo: &Value,
    proveedores: &Value,
    catalogo: &Map<String, Value>,
    direccion: &Direccion,
) -> Option<Vec<Ajuste>> {
    let mut ventanas = Map::new();
    for (ident, spec) in catalogo {
        ventanas.insert(
            ident.clone(),
            json!(modelos_harness_extra::ventana(spec.as_object()?)?),
        );
    }
    ventanas.sort_keys();
    let modelos: Map<String, Value> = ventanas
        .iter()
        .map(|(ident, v)| (ident.clone(), json!({"context_length": v})))
        .collect();
    let mut out = Vec::new();

    // `cfg.get("custom_providers") or []`, recorrido con `enumerate`.
    let (largo, propio) = match proveedores {
        v if !verdadero(Some(v)) => (0, None),
        Value::Array(lista) => (
            lista.len(),
            lista.iter().position(|p| {
                p.as_object()
                    .and_then(|p| p.get("name"))
                    .is_some_and(|n| n == PROVEEDOR)
            }),
        ),
        Value::Object(mapa) => (mapa.len(), None),
        Value::String(texto) => (texto.chars().count(), None),
        _ => return None,
    };
    match propio.and_then(|i| Some((i, proveedores.get(i)?.as_object()?))) {
        None => out.push(Ajuste::Poner(
            format!("custom_providers.{largo}"),
            json!({"name": PROVEEDOR, "base_url": direccion.url, "api_key": "local",
                   "discover_models": false, "models": modelos}),
        )),
        Some((i, p)) => {
            if p.get("base_url").is_none_or(|v| *v != direccion.url) {
                out.push(Ajuste::Poner(
                    format!("custom_providers.{i}.base_url"),
                    json!(direccion.url),
                ));
            }
            let modelos = Value::Object(modelos);
            if !p.get("models").is_some_and(|v| py::igual(v, &modelos)) {
                out.push(Ajuste::Poner(
                    format!("custom_providers.{i}.models"),
                    modelos,
                ));
            }
            if p.contains_key("extra_body") {
                out.push(Ajuste::Quitar(format!("custom_providers.{i}.extra_body")));
            }
            if let Some(v) = ventana_de(&ventanas, p.get("model")).ok()?
                && !p.get("context_length").is_some_and(|c| py::igual(c, v))
            {
                out.push(Ajuste::Poner(
                    format!("custom_providers.{i}.context_length"),
                    v.clone(),
                ));
            }
        }
    }

    out.extend(cambios_del_modelo(modelo, &ventanas, direccion)?);
    Some(out)
}

/// `x in catalogo` con una lista o un objeto: el original lanza `TypeError`.
struct SinHash;

/// La ventana del modelo que nombra `valor`, si está en el catálogo.
fn ventana_de<'v>(
    ventanas: &'v Map<String, Value>,
    valor: Option<&Value>,
) -> Result<Option<&'v Value>, SinHash> {
    match valor {
        Some(Value::Array(_) | Value::Object(_)) => Err(SinHash),
        Some(Value::String(ident)) => Ok(ventanas.get(ident)),
        _ => Ok(None),
    }
}

/// Los ajustes de `model.*`, solo si el modelo en uso lo sirve su gestor.
fn cambios_del_modelo(
    modelo: &Value,
    ventanas: &Map<String, Value>,
    direccion: &Direccion,
) -> Option<Vec<Ajuste>> {
    let mut out = Vec::new();
    // `cfg.get("model") or {}`: lo verdadero que no es un objeto no tiene `.get`.
    let vacio = Map::new();
    let m = match modelo {
        v if !verdadero(Some(v)) => &vacio,
        Value::Object(m) => m,
        _ => return None,
    };
    let base = match m.get("base_url") {
        Some(v) if verdadero(Some(v)) => py::texto_de(Some(v)),
        _ => String::new(),
    };
    let url = Url::analizar(&base)?;
    let custom = m.get("provider").is_some_and(|p| p == "custom");
    let es_local = custom
        && url
            .host
            .as_deref()
            .is_some_and(|h| h == "127.0.0.1" || h == "localhost");
    if es_local
        && url
            .puerto()
            .ok()?
            .is_some_and(|p| p == PUERTO_ANTIGUO || direccion.suyos.contains(&p))
    {
        if m.get("base_url").is_none_or(|v| *v != direccion.url) {
            out.push(Ajuste::Poner(
                "model.base_url".to_owned(),
                json!(direccion.url),
            ));
        }
        if let Some(v) = ventana_de(ventanas, m.get("default")).ok()?
            && !m.get("context_length").is_some_and(|c| py::igual(c, v))
        {
            out.push(Ajuste::Poner("model.context_length".to_owned(), v.clone()));
        }
    }
    Some(out)
}

/// Lo que `urlparse` da de una URL para `hostname` y `port`.
struct Url<'a> {
    /// `hostname`: el anfitrión en minúsculas (lo que va antes de `%` se pasa a minúsculas).
    host: Option<String>,
    /// El texto del puerto, sin convertir (la conversión puede lanzar).
    puerto: Option<&'a str>,
}

impl<'a> Url<'a> {
    /// `urlparse(texto)`. `None` para lo que el original trata con reglas propias: corchetes (IPv6,
    /// que valida y puede rechazar), espacios, caracteres de control o no ASCII (que limpia o
    /// normaliza antes de cortar).
    fn analizar(texto: &'a str) -> Option<Self> {
        if !texto
            .bytes()
            .all(|b| (0x21..=0x7e).contains(&b) && b != b'[' && b != b']')
        {
            return None;
        }
        // El esquema: hasta el primer `:` si empieza por letra y solo lleva letras, cifras y `+-.`.
        let mut resto = texto;
        if let Some(i) = texto.find(':')
            && i > 0
            && texto.as_bytes()[0].is_ascii_alphabetic()
            && texto[..i]
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"+-.".contains(&b))
        {
            resto = &texto[i + 1..];
        }
        let Some(tras) = resto.strip_prefix("//") else {
            return Some(Self {
                host: None,
                puerto: None,
            });
        };
        let fin = tras.find(['/', '?', '#']).unwrap_or(tras.len());
        let netloc = &tras[..fin];
        let anfitrion = netloc.rsplit_once('@').map_or(netloc, |(_, a)| a);
        let (nombre, puerto) = anfitrion.split_once(':').unwrap_or((anfitrion, ""));
        let host = (!nombre.is_empty()).then(|| match nombre.split_once('%') {
            Some((antes, zona)) => format!("{}%{zona}", antes.to_ascii_lowercase()),
            None => nombre.to_ascii_lowercase(),
        });
        Some(Self {
            host,
            puerto: (!puerto.is_empty()).then_some(puerto),
        })
    }

    /// `port`: `Ok(None)` sin puerto; `Err` donde el original lanza `ValueError` al convertirlo (no
    /// son cifras o queda fuera de 0-65535), y entonces se declina.
    fn puerto(&self) -> Result<Option<u16>, PuertoInvalido> {
        let Some(texto) = self.puerto else {
            return Ok(None);
        };
        if !texto.bytes().all(|b| b.is_ascii_digit()) {
            return Err(PuertoInvalido);
        }
        // Los ceros a la izquierda valen.
        let sin_ceros = texto.trim_start_matches('0');
        if sin_ceros.is_empty() {
            return Ok(Some(0));
        }
        if sin_ceros.len() > 5 {
            return Err(PuertoInvalido);
        }
        sin_ceros
            .parse::<u16>()
            .map(Some)
            .map_err(|_| PuertoInvalido)
    }
}

/// El `ValueError` de `ParseResult.port`.
#[derive(Debug, PartialEq, Eq)]
struct PuertoInvalido;

/// Si `from harness_mantenimiento import en_uso` encontraría el módulo: en la carpeta real del
/// script (`backend/bin`), en el `PYTHONPATH` o en las carpetas de `gestor_modelos` que el original
/// añade a `sys.path` (`GESTOR_LIB`, el `backend`, su `lib` y `~/.local/lib`, hasta añadir una que no
/// estuviera ya).
fn guarda_visible(entorno: &Entorno) -> bool {
    let backend = paquete::backend_del_original().map(|b| b.to_string_lossy().into_owned());
    let carpeta_bin = backend.as_deref().map(|b| format!("{b}/bin"));
    let pythonpath: Vec<String> = entorno
        .var("PYTHONPATH")
        .unwrap_or_default()
        .split(':')
        .filter(|d| !d.is_empty())
        .map(str::to_owned)
        .collect();
    let mut ruta: Vec<String> = carpeta_bin.into_iter().chain(pythonpath).collect();
    let candidatas = [
        entorno.var_no_vacia("GESTOR_LIB").map(str::to_owned),
        backend.clone(),
        backend.as_deref().map(|b| format!("{b}/lib")),
        Some(format!("{}/.local/lib", entorno.expandir("~"))),
    ];
    for candidata in candidatas.into_iter().flatten() {
        if Path::new(&candidata).join("gestor_modelos").is_dir() && !ruta.contains(&candidata) {
            ruta.push(candidata);
            break;
        }
    }
    ruta.iter()
        .any(|d| Path::new(d).join("harness_mantenimiento.py").is_file())
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeSet;

    use serde_json::json;

    use super::{Ajuste, Direccion, Url, cambios};

    fn claves(ajustes: &[Ajuste]) -> Vec<String> {
        ajustes
            .iter()
            .map(|a| format!("{} {}", a.accion(), a.clave()))
            .collect()
    }

    #[test]
    fn la_url_da_el_anfitrion_y_el_puerto_como_urlparse() {
        let url = Url::analizar("http://user@LocalHost:08796/v1").expect("url");
        assert_eq!(url.host.as_deref(), Some("localhost"));
        assert_eq!(url.puerto(), Ok(Some(8796)));
        let sin_esquema = Url::analizar("127.0.0.1:8796/v1").expect("url");
        assert_eq!(sin_esquema.host, None);
        assert!(
            Url::analizar("http://h:99999")
                .expect("url")
                .puerto()
                .is_err()
        );
        assert!(Url::analizar("http://h:8a").expect("url").puerto().is_err());
        assert!(Url::analizar("http://[::1]:8796").is_none());
        assert!(Url::analizar("http://h /").is_none());
    }

    fn de_fabrica() -> Direccion {
        Direccion {
            url: "http://127.0.0.1:8796/v1".to_owned(),
            suyos: BTreeSet::from([8796, 8930, 8931]),
        }
    }

    #[test]
    fn tras_mudarse_dos_veces_el_modelo_elegido_lo_sigue() {
        let catalogo = json!({"a": {"contexto": 4096}});
        let catalogo = catalogo.as_object().expect("objeto");
        let proveedores = json!([{"name": "local-llamacpp", "base_url": "http://127.0.0.1:8930/v1",
                                  "models": {"a": {"context_length": 4096}}}]);
        let modelo = json!({"provider": "custom", "base_url": "http://127.0.0.1:8930/v1", "default": "a",
                            "context_length": 4096});
        let direccion = Direccion {
            url: "http://127.0.0.1:8931/v1".to_owned(),
            ..de_fabrica()
        };
        let ajustes = cambios(&modelo, &proveedores, catalogo, &direccion).expect("cambios");
        assert_eq!(
            claves(&ajustes),
            ["set custom_providers.0.base_url", "set model.base_url"]
        );
    }

    #[test]
    fn un_proveedor_propio_al_dia_no_pide_nada() {
        let catalogo = json!({"a": {"contexto": 4096}});
        let catalogo = catalogo.as_object().expect("objeto");
        let proveedores = json!([{"name": "local-llamacpp", "base_url": "http://127.0.0.1:8796/v1",
                                  "models": {"a": {"context_length": 4096.0}}, "model": "a",
                                  "context_length": 4096}]);
        let modelo =
            json!({"provider": "custom", "base_url": "http://localhost:8770/v1", "default": "a"});
        let ajustes = cambios(&modelo, &proveedores, catalogo, &de_fabrica()).expect("cambios");
        assert_eq!(
            claves(&ajustes),
            ["set model.base_url", "set model.context_length"]
        );
    }

    #[test]
    fn lo_que_el_original_no_puede_recorrer_declina() {
        let catalogo = json!({});
        let catalogo = catalogo.as_object().expect("objeto");
        assert!(cambios(&json!(null), &json!(5), catalogo, &de_fabrica()).is_none());
        assert!(cambios(&json!("x"), &json!(null), catalogo, &de_fabrica()).is_none());
        let modelo =
            json!({"provider": "custom", "base_url": "http://127.0.0.1:8796", "default": [1]});
        assert!(cambios(&modelo, &json!(null), catalogo, &de_fabrica()).is_none());
        let ajustes =
            cambios(&json!(null), &json!("ab"), catalogo, &de_fabrica()).expect("cambios");
        assert_eq!(claves(&ajustes), ["set custom_providers.2"]);
    }
}
