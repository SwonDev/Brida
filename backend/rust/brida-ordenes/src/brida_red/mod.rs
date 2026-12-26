//! `brida-red`: mantiene montados los volúmenes de red configurados en Brida (`almacenamiento.json`).
//!
//! Lee `~/.config/brida/almacenamiento.json` (o `BRIDA_ALMACENAMIENTO_CONFIG`), filtra el troncal y
//! los volúmenes adicionales con identificador `red:<tipo>://<host>[:<puerto>]/<recurso>` y, en
//! cada pasada:
//! 1. Comprueba la tabla de montajes (`/sbin/mount`) sin tocar ningún volumen.
//! 2. Sondea por TCP el anfitrión (plazo 1 s); si no responde, lo anota y espera a la siguiente
//!    pasada sin intentar montar.
//! 3. Si responde desde una red en la que nunca se vio montado, no hace nada: allí ese nombre puede ser
//!    de otro equipo, que recibiría la contraseña. Las redes se aprenden al verlo montado ([`redes`]).
//! 4. Si la red es conocida, lo monta con `mount volume` de `osascript` (la URL va como argumento, nunca
//!    interpolada) y aplica retroceso (1 min, 5 min) y pausa tras 3 fallos seguidos hasta que el
//!    anfitrión se desconecte y vuelva.
//!
//! Una sola pasada a la vez mediante [`Cerrojo::intentar`] sobre `<estado>/candado`.

mod redes;

use std::collections::HashSet;
use std::fs::{DirBuilder, OpenOptions};
use std::io::Write as _;
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::sync::LazyLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use regex::Regex;
use serde_json::{Map, Value};

use brida_nucleo::{Cerrojo, Entorno, Error, json_py};

use crate::Fila;
use crate::harness::{FalloHijo, corre};

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("brida-red", None, ejecutar)];

const AYUDA: &str = "uso: brida-red [--seco]

Mantiene montados los volúmenes de red configurados en Brida.
Con --seco informa de lo que haría sin montar nada ni escribir estado.";

const REGISTRO_MAX: u64 = 512 * 1024;
const ESPERAS_S: [u64; 2] = [60, 300];
const MAX_FALLOS: u64 = 3;
const PLAZO_MONTAJE_S: u64 = 30;
const PLAZO_SONDA: Duration = Duration::from_secs(1);
const PLAZO_MOUNT: Duration = Duration::from_secs(10);

static IDENTIFICADOR: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"^red:(?P<tipo>smbfs|afpfs|nfs|webdav)://(?P<host>[A-Za-z0-9.-]+)(?::(?P<puerto>[0-9]{1,5}))?/(?P<recurso>[^@:\s\x00-\x1f]+)$",
    )
    .ok()
});

static LINEA_MOUNT: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^(?P<de>.+?) on (?P<en>/.*?) \((?P<tipo>[a-z0-9]+)[,)]").ok());

/// Esquema de `mount volume` y puerto por defecto para cada tipo montable.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TipoRed {
    Smbfs,
    Afpfs,
    Nfs,
    Webdav,
}

impl TipoRed {
    fn desde_texto(texto: &str) -> Option<Self> {
        match texto {
            "smbfs" => Some(Self::Smbfs),
            "afpfs" => Some(Self::Afpfs),
            "nfs" => Some(Self::Nfs),
            "webdav" => Some(Self::Webdav),
            _ => None,
        }
    }

    fn esquema_y_puerto(self) -> Option<(&'static str, u16)> {
        match self {
            Self::Smbfs => Some(("smb", 445)),
            Self::Afpfs => Some(("afp", 548)),
            Self::Nfs => Some(("nfs", 2049)),
            Self::Webdav => None,
        }
    }
}

/// Volumen de red declarado en `almacenamiento.json`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct VolumenRed {
    id: String,
    tipo: TipoRed,
    host: String,
    puerto: Option<u16>,
    recurso: String,
    ruta: Option<String>,
}

/// Montaje de red leído de `/sbin/mount`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct MontajeRed {
    tipo: TipoRed,
    host: String,
    recurso: String,
    en: String,
}

/// Rutas de configuración y estado de `brida-red`.
#[derive(Debug, Clone)]
struct RutasRed {
    config: PathBuf,
    carpeta_estado: PathBuf,
    estado: PathBuf,
    registro: PathBuf,
    candado: PathBuf,
}

impl RutasRed {
    fn desde_entorno(entorno: &Entorno) -> Self {
        let config = entorno.expandir(
            entorno
                .var_no_vacia("BRIDA_ALMACENAMIENTO_CONFIG")
                .unwrap_or("~/.config/brida/almacenamiento.json"),
        );
        let carpeta_estado = PathBuf::from(
            entorno.expandir(
                entorno
                    .var_no_vacia("BRIDA_RED_ESTADO")
                    .unwrap_or("~/.local/state/brida-red"),
            ),
        );
        Self {
            config: PathBuf::from(config),
            estado: carpeta_estado.join("estado.json"),
            registro: carpeta_estado.join("brida-red.log"),
            candado: carpeta_estado.join("candado"),
            carpeta_estado,
        }
    }
}

/// Operaciones externas inyectables para probar `brida-red` sin red, `/sbin/mount` ni `osascript`.
trait SistemaRed {
    fn montajes_de_red(&mut self) -> Vec<MontajeRed>;
    /// Las huellas de la red desde la que responde `host`, o `None` si no responde.
    fn alcanzar(&mut self, host: &str, puerto: u16) -> Option<Vec<String>>;
    fn montar(&mut self, vol: &VolumenRed) -> (bool, String);
    fn ahora(&self) -> f64;
    fn fecha_log(&self) -> String;
    fn fecha_iso(&self) -> String;
    fn esperas_s(&self) -> [u64; 2] {
        ESPERAS_S
    }
}

struct SistemaReal;

impl SistemaRed for SistemaReal {
    fn montajes_de_red(&mut self) -> Vec<MontajeRed> {
        let Ok(terminado) = corre(Command::new("/sbin/mount"), PLAZO_MOUNT) else {
            return Vec::new();
        };
        analizar_montajes(&terminado.stdout)
    }

    fn alcanzar(&mut self, host: &str, puerto: u16) -> Option<Vec<String>> {
        redes::alcanzar(host, puerto, PLAZO_SONDA)
    }

    fn montar(&mut self, vol: &VolumenRed) -> (bool, String) {
        let Some(url) = url_montaje(vol) else {
            return (false, "tipo sin montaje automático".to_owned());
        };
        // La URL va como argumento del guion, nunca interpolada en el código AppleScript.
        let guion = "on run argv\nmount volume (item 1 of argv)\nend run";
        let mut orden = Command::new("/usr/bin/osascript");
        orden.args(["-e", guion, &url]);
        match corre(orden, Duration::from_secs(PLAZO_MONTAJE_S)) {
            Ok(terminado) => {
                if terminado.codigo != Some(0) {
                    let texto = if terminado.stderr.is_empty() {
                        terminado.stdout
                    } else {
                        terminado.stderr
                    };
                    let detalle: String = texto.trim().chars().take(300).collect();
                    let motivo = if detalle.is_empty() {
                        format!("código {}", terminado.codigo.unwrap_or(-1))
                    } else {
                        detalle
                    };
                    return (false, motivo);
                }
                (true, terminado.stdout.trim().to_owned())
            }
            Err(FalloHijo::Tiempo) => (false, format!("sin respuesta en {PLAZO_MONTAJE_S} s")),
            Err(FalloHijo::NoArranca(error)) => (false, error.to_string()),
        }
    }

    fn ahora(&self) -> f64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0.0, |d| d.as_secs_f64())
    }

    fn fecha_log(&self) -> String {
        jiff::ZonedDateTime::now()
            .strftime("%Y-%m-%d %H:%M:%S")
            .to_string()
    }

    fn fecha_iso(&self) -> String {
        jiff::ZonedDateTime::now()
            .strftime("%Y-%m-%dT%H:%M:%S%z")
            .to_string()
    }
}

/// Modo de ejecución de `brida-red`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ModoPasada {
    Real,
    Seco,
}

/// Punto de entrada de la orden `brida-red`.
pub(crate) fn ejecutar(args: &[String]) -> ExitCode {
    let mut modo = ModoPasada::Real;
    for arg in args {
        match arg.as_str() {
            "-h" | "--help" => {
                let _ = writeln!(std::io::stdout(), "{AYUDA}");
                return ExitCode::SUCCESS;
            }
            "--seco" => modo = ModoPasada::Seco,
            otro => {
                let _ = writeln!(
                    std::io::stderr(),
                    "brida-red: argumento no reconocido: {otro}"
                );
                return ExitCode::from(2);
            }
        }
    }
    let Ok(entorno) = Entorno::del_proceso() else {
        return ExitCode::FAILURE;
    };
    let rutas = RutasRed::desde_entorno(&entorno);
    if crear_carpeta_privada(&rutas.carpeta_estado).is_err() {
        return ExitCode::FAILURE;
    }
    let _candado = match Cerrojo::intentar(&rutas.candado) {
        Ok(cerrojo) => cerrojo,
        Err(Error::CerrojoOcupado { .. }) => return ExitCode::SUCCESS,
        Err(error) => {
            let _ = writeln!(std::io::stderr(), "brida-red: {error}");
            return ExitCode::FAILURE;
        }
    };
    let mut sistema = SistemaReal;
    let mut stdout = std::io::stdout();
    pasada(&rutas, modo, &mut sistema, &mut stdout)
}

fn crear_carpeta_privada(ruta: &Path) -> std::io::Result<()> {
    DirBuilder::new().recursive(true).mode(0o700).create(ruta)
}

fn registrar(rutas: &RutasRed, fecha: &str, texto: &str) {
    let linea = format!("{fecha} {texto}\n");
    let escrito = (|| -> std::io::Result<()> {
        crear_carpeta_privada(&rutas.carpeta_estado)?;
        if let Ok(datos) = std::fs::metadata(&rutas.registro)
            && datos.len() > REGISTRO_MAX
        {
            let mut respaldo = rutas.registro.as_os_str().to_os_string();
            respaldo.push(".1");
            std::fs::rename(&rutas.registro, respaldo)?;
        }
        let mut archivo = OpenOptions::new()
            .append(true)
            .create(true)
            .open(&rutas.registro)?;
        archivo.write_all(linea.as_bytes())
    })();
    if escrito.is_err() {
        let _ = std::io::stderr().write_all(linea.as_bytes());
    }
}

fn cargar_json(ruta: &Path) -> Map<String, Value> {
    let Ok(texto) = std::fs::read_to_string(ruta) else {
        return Map::new();
    };
    match serde_json::from_str::<Value>(&texto) {
        Ok(Value::Object(mapa)) => mapa,
        _ => Map::new(),
    }
}

fn guardar_estado(rutas: &RutasRed, estado: &Value) {
    if crear_carpeta_privada(&rutas.carpeta_estado).is_err() {
        return;
    }
    let contenido = json_py::volcar_con_sangria(estado, 1);
    let semilla = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    for intento in 0..16_u128 {
        let temporal = rutas.carpeta_estado.join(format!(
            ".estado-{:x}-{:x}",
            semilla.wrapping_add(intento),
            std::process::id()
        ));
        let Ok(mut archivo) = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporal)
        else {
            continue;
        };
        let resultado = archivo
            .write_all(contenido.as_bytes())
            .and_then(|()| archivo.flush())
            .and_then(|()| {
                std::fs::set_permissions(&temporal, std::fs::Permissions::from_mode(0o600))
            })
            .and_then(|()| std::fs::rename(&temporal, &rutas.estado));
        drop(archivo);
        if resultado.is_err() {
            let _ = std::fs::remove_file(&temporal);
        }
        return;
    }
}

/// Extrae el troncal y los adicionales con identificador `red:`, sin repetir y sin registrar secretos.
fn volumenes_de_red(
    config: &Map<String, Value>,
    mut al_descartar: impl FnMut(&str),
) -> Vec<VolumenRed> {
    let Some(patron) = IDENTIFICADOR.as_ref() else {
        return Vec::new();
    };
    let mut candidatos: Vec<&Value> = Vec::new();
    if let Some(troncal) = config.get("troncal") {
        candidatos.push(troncal);
    }
    if let Some(adicionales) = config.get("adicionales").and_then(Value::as_array) {
        for adicional in adicionales {
            if let Some(vol) = adicional.as_object().and_then(|a| a.get("volumen")) {
                candidatos.push(vol);
            }
        }
    }
    let mut vistos = HashSet::new();
    let mut salida = Vec::new();
    for candidato in candidatos {
        let Some(obj) = candidato.as_object() else {
            continue;
        };
        let Some(ident) = obj
            .get("uuid")
            .and_then(Value::as_str)
            .filter(|u| u.starts_with("red:"))
        else {
            continue;
        };
        let captura = patron.captures(ident);
        let puerto = captura
            .as_ref()
            .and_then(|c| c.name("puerto"))
            .map(|p| p.as_str().parse::<u32>());
        let puerto_valido = match puerto {
            None => Some(None),
            Some(Ok(p)) if (1..=65_535).contains(&p) => u16::try_from(p).ok().map(Some),
            Some(_) => None,
        };
        let (Some(captura), Some(puerto)) = (captura, puerto_valido) else {
            al_descartar("identificador de red no válido en la configuración; se omite");
            continue;
        };
        let Some(tipo) = TipoRed::desde_texto(&captura["tipo"]) else {
            continue;
        };
        let clave = ident.to_lowercase();
        if !vistos.insert(clave) {
            continue;
        }
        let ruta = obj.get("ruta").and_then(Value::as_str).map(str::to_owned);
        salida.push(VolumenRed {
            id: ident.to_owned(),
            tipo,
            host: captura["host"].to_lowercase(),
            puerto,
            recurso: captura["recurso"].to_owned(),
            ruta,
        });
    }
    salida
}

/// Analiza la salida de `/sbin/mount` y devuelve solo los montajes de red.
fn analizar_montajes(texto: &str) -> Vec<MontajeRed> {
    let Some(patron) = LINEA_MOUNT.as_ref() else {
        return Vec::new();
    };
    let mut salida = Vec::new();
    for linea in texto.lines() {
        let Some(captura) = patron.captures(linea) else {
            continue;
        };
        let Some(tipo) = TipoRed::desde_texto(&captura["tipo"]) else {
            continue;
        };
        let de = &captura["de"];
        let fuente = de.strip_prefix("//").unwrap_or(de);
        let (host, recurso) = if tipo == TipoRed::Nfs {
            let (h, r) = fuente.split_once(':').unwrap_or((fuente, ""));
            (h, r.trim_start_matches('/'))
        } else {
            let (autoridad, r) = fuente.split_once('/').unwrap_or((fuente, ""));
            let sin_usuario = autoridad.rsplit('@').next().unwrap_or_default();
            let h = sin_usuario.split(';').next().unwrap_or_default();
            (h, r)
        };
        salida.push(MontajeRed {
            tipo,
            host: host.to_lowercase(),
            recurso: recurso.to_owned(),
            en: captura["en"].to_owned(),
        });
    }
    salida
}

fn montado<'a>(vol: &VolumenRed, montajes: &'a [MontajeRed]) -> Option<&'a MontajeRed> {
    montajes.iter().find(|m| {
        m.tipo == vol.tipo
            && m.host == vol.host
            && if vol.tipo == TipoRed::Nfs {
                m.recurso == vol.recurso
            } else {
                m.recurso.to_lowercase() == vol.recurso.to_lowercase()
            }
    })
}

fn nombre_base(ruta: &str) -> &str {
    let corte = ruta.rfind('/').map_or(0, |i| i + 1);
    ruta.get(corte..).unwrap_or_default()
}

fn normalizar_ruta(ruta: &str) -> String {
    if ruta.is_empty() {
        return ".".to_owned();
    }
    let barras = if ruta.starts_with("//") && !ruta.starts_with("///") {
        2
    } else {
        usize::from(ruta.starts_with('/'))
    };
    let mut nuevas: Vec<&str> = Vec::new();
    for pieza in ruta.split('/') {
        if pieza.is_empty() || pieza == "." {
            continue;
        }
        if pieza != ".." || (barras == 0 && nuevas.is_empty()) || nuevas.last() == Some(&"..") {
            nuevas.push(pieza);
        } else if !nuevas.is_empty() {
            nuevas.pop();
        }
    }
    let cuerpo = nuevas.join("/");
    let resultado = format!("{}{cuerpo}", "/".repeat(barras));
    if resultado.is_empty() {
        ".".to_owned()
    } else {
        resultado
    }
}

/// Construye la URL de `mount volume`, conservando las mayúsculas del nombre de `ruta` si coincide.
fn url_montaje(vol: &VolumenRed) -> Option<String> {
    let (esquema, _) = vol.tipo.esquema_y_puerto()?;
    let mut recurso = if vol.tipo == TipoRed::Nfs {
        format!("/{}", vol.recurso)
    } else {
        vol.recurso.clone()
    };
    let nombre = nombre_base(vol.ruta.as_deref().unwrap_or_default());
    if vol.tipo != TipoRed::Nfs
        && !recurso.contains('/')
        && nombre.to_lowercase() == recurso.to_lowercase()
    {
        nombre.clone_into(&mut recurso);
    }
    let autoridad = match vol.puerto {
        Some(puerto) => format!("{}:{puerto}", vol.host),
        None => vol.host.clone(),
    };
    if vol.tipo == TipoRed::Nfs {
        Some(format!("nfs://{autoridad}{recurso}"))
    } else {
        Some(format!(
            "{esquema}://{autoridad}/{}",
            recurso.trim_start_matches('/')
        ))
    }
}

fn conectado(vol: &VolumenRed, hallado: &MontajeRed, redes: &[String]) -> Value {
    let mut estado = Map::new();
    estado.insert("situacion".to_owned(), Value::from("montado"));
    estado.insert("en".to_owned(), Value::from(hallado.en.as_str()));
    estado.insert("fallos".to_owned(), Value::from(0));
    estado.insert("proximo".to_owned(), Value::from(0));
    if let Some(ruta) = vol.ruta.as_deref().filter(|r| !r.is_empty())
        && normalizar_ruta(&hallado.en) != normalizar_ruta(ruta)
    {
        estado.insert(
            "aviso".to_owned(),
            Value::from(format!(
                "montado en {}, Brida lo espera en {ruta}",
                hallado.en
            )),
        );
    }
    estado.insert("redes".to_owned(), Value::from(redes));
    Value::Object(estado)
}

fn entero_fallos(previo: &Map<String, Value>) -> u64 {
    match previo.get("fallos") {
        Some(Value::Number(n)) => n
            .as_u64()
            .or_else(|| n.as_i64().and_then(|v| u64::try_from(v).ok()))
            .or_else(|| {
                n.as_f64()
                    .filter(|f| f.is_finite() && *f >= 0.0)
                    .and_then(|f| format!("{:.0}", f.trunc()).parse().ok())
            })
            .unwrap_or(0),
        Some(Value::Bool(true)) => 1,
        _ => 0,
    }
}

fn numero_proximo(previo: &Map<String, Value>) -> f64 {
    match previo.get("proximo") {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0),
        Some(Value::Bool(true)) => 1.0,
        _ => 0.0,
    }
}

fn estado_simple(situacion: &str) -> Value {
    let mut mapa = Map::new();
    mapa.insert("situacion".to_owned(), Value::from(situacion));
    mapa.insert("fallos".to_owned(), Value::from(0));
    mapa.insert("proximo".to_owned(), Value::from(0));
    Value::Object(mapa)
}

fn estado_con_redes(situacion: &str, redes: &[String]) -> Value {
    let mut estado = estado_simple(situacion);
    if let Some(mapa) = estado.as_object_mut() {
        mapa.insert("redes".to_owned(), Value::from(redes));
    }
    estado
}

fn con_situacion(previo: &Map<String, Value>, situacion: &str) -> Value {
    let mut mapa = previo.clone();
    mapa.insert("situacion".to_owned(), Value::from(situacion));
    Value::Object(mapa)
}

fn intentar_montaje(
    vol: &VolumenRed,
    rutas: &RutasRed,
    (fallos_prev, conocidas): (u64, &[String]),
    ahora: f64,
    esperas: [u64; 2],
    sistema: &mut dyn SistemaRed,
) -> Value {
    let (ok, detalle) = sistema.montar(vol);
    let hallado = if ok {
        let recientes = sistema.montajes_de_red();
        montado(vol, &recientes).cloned()
    } else {
        None
    };
    if let Some(hallado) = hallado {
        let texto_detalle = if detalle.is_empty() {
            "sin detalle"
        } else {
            detalle.as_str()
        };
        registrar(
            rutas,
            &sistema.fecha_log(),
            &format!("{} montado ({texto_detalle})", vol.id),
        );
        return conectado(vol, &hallado, conocidas);
    }
    let fallos = fallos_prev + 1;
    let indice = usize::try_from(fallos.min(u64::try_from(esperas.len()).unwrap_or(2)))
        .unwrap_or(1)
        .saturating_sub(1);
    let espera = esperas[indice];
    let siguiente = if fallos < MAX_FALLOS {
        format!("siguiente intento en {} min", espera / 60)
    } else {
        "no se reintenta más".to_owned()
    };
    registrar(
        rutas,
        &sistema.fecha_log(),
        &format!("{}: no se pudo montar ({detalle}); {siguiente}", vol.id),
    );
    let mut reg = Map::new();
    reg.insert("situacion".to_owned(), Value::from("error"));
    reg.insert("error".to_owned(), Value::from(detalle));
    reg.insert("fallos".to_owned(), Value::from(fallos));
    let espera_f = f64::from(u32::try_from(espera).unwrap_or(u32::MAX));
    reg.insert("proximo".to_owned(), Value::from(ahora + espera_f));
    reg.insert("redes".to_owned(), Value::from(conocidas));
    Value::Object(reg)
}

/// Anota `texto` solo la primera vez que un volumen pasa a la situación `nueva`.
fn al_cambiar(
    rutas: &RutasRed,
    sistema: &dyn SistemaRed,
    previa: Option<&str>,
    nueva: &str,
    texto: &str,
) {
    if previa != Some(nueva) {
        registrar(rutas, &sistema.fecha_log(), texto);
    }
}

/// Lo que comparten los volúmenes de una pasada.
struct Pasada<'a> {
    rutas: &'a RutasRed,
    modo: ModoPasada,
    montajes: Vec<MontajeRed>,
    ahora: f64,
    esperas: [u64; 2],
}

impl Pasada<'_> {
    /// El estado que le queda a `vol`, montándolo si toca.
    fn revisar(
        &self,
        vol: &VolumenRed,
        previo: &Map<String, Value>,
        sistema: &mut dyn SistemaRed,
        salida: &mut dyn std::io::Write,
    ) -> Value {
        let fallos_prev = entero_fallos(previo);
        let proximo_prev = numero_proximo(previo);
        let situacion_prev = previo.get("situacion").and_then(Value::as_str);
        let conocidas = redes::conocidas(previo);

        if let Some(hallado) = montado(vol, &self.montajes) {
            al_cambiar(
                self.rutas,
                sistema,
                situacion_prev,
                "montado",
                &format!("{} conectado en {}", vol.id, hallado.en),
            );
            let puerto = vol
                .tipo
                .esquema_y_puerto()
                .map(|(_, puerto)| vol.puerto.unwrap_or(puerto));
            let redes = match puerto {
                Some(puerto) if conocidas.is_empty() || situacion_prev != Some("montado") => {
                    let esta = sistema.alcanzar(&vol.host, puerto).unwrap_or_default();
                    redes::sumar(conocidas, esta)
                }
                _ => conocidas,
            };
            return conectado(vol, hallado, &redes);
        }
        let Some((_, puerto_defecto)) = vol.tipo.esquema_y_puerto() else {
            return estado_simple("sin_montaje_automatico");
        };
        let puerto = vol.puerto.unwrap_or(puerto_defecto);
        let Some(esta) = sistema.alcanzar(&vol.host, puerto) else {
            al_cambiar(
                self.rutas,
                sistema,
                situacion_prev,
                "sin_respuesta",
                &format!(
                    "{}: el anfitrión no responde; se reintenta cuando vuelva",
                    vol.id
                ),
            );
            return estado_con_redes("sin_respuesta", &conocidas);
        };
        if !esta.iter().any(|red| conocidas.contains(red)) {
            al_cambiar(
                self.rutas,
                sistema,
                situacion_prev,
                "otra_red",
                &format!(
                    "{}: no se monta solo porque en esta red aún no se ha conectado; hazlo una vez desde el Finder",
                    vol.id
                ),
            );
            return estado_con_redes("otra_red", &conocidas);
        }
        if fallos_prev >= MAX_FALLOS {
            al_cambiar(
                self.rutas,
                sistema,
                situacion_prev,
                "pausado",
                &format!(
                    "{}: {MAX_FALLOS} fallos seguidos; no se reintenta hasta reconectar el anfitrión",
                    vol.id
                ),
            );
            return con_situacion(previo, "pausado");
        }
        if self.ahora < proximo_prev {
            return con_situacion(previo, "esperando");
        }
        if self.modo == ModoPasada::Seco {
            let _ = writeln!(salida, "montaría {}", vol.id);
            return Value::Object(previo.clone());
        }
        intentar_montaje(
            vol,
            self.rutas,
            (fallos_prev, &conocidas),
            self.ahora,
            self.esperas,
            sistema,
        )
    }
}

fn pasada(
    rutas: &RutasRed,
    modo: ModoPasada,
    sistema: &mut dyn SistemaRed,
    salida: &mut dyn std::io::Write,
) -> ExitCode {
    let config = cargar_json(&rutas.config);
    if !json_py::igual_a_uno(config.get("version")) {
        return ExitCode::SUCCESS;
    }
    let fecha_log = sistema.fecha_log();
    let volumenes = volumenes_de_red(&config, |texto| registrar(rutas, &fecha_log, texto));
    let anterior_doc = cargar_json(&rutas.estado);
    let anterior = anterior_doc.get("volumenes").and_then(Value::as_object);
    let mut nuevo = Map::new();
    let montajes = if volumenes.is_empty() {
        Vec::new()
    } else {
        sistema.montajes_de_red()
    };
    let pasada = Pasada {
        rutas,
        modo,
        montajes,
        ahora: sistema.ahora(),
        esperas: sistema.esperas_s(),
    };
    for vol in &volumenes {
        let previo = anterior
            .and_then(|m| m.get(&vol.id))
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        nuevo.insert(
            vol.id.clone(),
            pasada.revisar(vol, &previo, sistema, salida),
        );
    }
    if modo == ModoPasada::Real {
        let mut documento = Map::new();
        documento.insert("version".to_owned(), Value::from(1));
        documento.insert("fecha".to_owned(), Value::from(sistema.fecha_iso()));
        documento.insert("volumenes".to_owned(), Value::Object(nuevo));
        guardar_estado(rutas, &Value::Object(documento));
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    const MOUNT_SMB: &str = "//usuario@192.0.2.10/DatosPrueba on /Volumes/DatosPrueba (smbfs, nodev, nosuid, mounted by x)";

    struct DobleSistema {
        montajes_crudos: Vec<String>,
        responde: bool,
        red: &'static str,
        sondas: Vec<(String, u16)>,
        montados: Vec<String>,
        montar_ok: bool,
        montar_detalle: String,
        añadir_al_montar: bool,
        ahora: f64,
        esperas: [u64; 2],
    }

    impl DobleSistema {
        fn nuevo() -> Self {
            Self {
                montajes_crudos: Vec::new(),
                responde: true,
                red: "casa",
                sondas: Vec::new(),
                montados: Vec::new(),
                montar_ok: true,
                montar_detalle: "ok".to_owned(),
                añadir_al_montar: true,
                ahora: 1_000.0,
                esperas: ESPERAS_S,
            }
        }
    }

    impl SistemaRed for DobleSistema {
        fn montajes_de_red(&mut self) -> Vec<MontajeRed> {
            analizar_montajes(&self.montajes_crudos.join("\n"))
        }

        fn alcanzar(&mut self, host: &str, puerto: u16) -> Option<Vec<String>> {
            self.sondas.push((host.to_owned(), puerto));
            self.responde.then(|| vec![self.red.to_owned()])
        }

        fn montar(&mut self, vol: &VolumenRed) -> (bool, String) {
            self.montados.push(vol.id.clone());
            if self.montar_ok && self.añadir_al_montar {
                self.montajes_crudos.push(MOUNT_SMB.to_owned());
            }
            (self.montar_ok, self.montar_detalle.clone())
        }

        fn ahora(&self) -> f64 {
            self.ahora
        }

        fn fecha_log(&self) -> String {
            "2026-12-13 10:00:00".to_owned()
        }

        fn fecha_iso(&self) -> String {
            "2026-12-13T10:00:00+0000".to_owned()
        }

        fn esperas_s(&self) -> [u64; 2] {
            self.esperas
        }
    }

    fn rutas_temp(nombre: &str) -> (PathBuf, RutasRed) {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let base = std::env::temp_dir().join(format!(
            "brida-red-test-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&base).unwrap();
        let carpeta_estado = base.join("estado");
        let rutas = RutasRed {
            config: base.join("almacenamiento.json"),
            estado: carpeta_estado.join("estado.json"),
            registro: carpeta_estado.join("brida-red.log"),
            candado: carpeta_estado.join("candado"),
            carpeta_estado,
        };
        (base, rutas)
    }

    fn escribir_config(rutas: &RutasRed, troncal_id: &str, ruta: &str, extra: &Value) {
        let datos = json!({
            "version": 1,
            "troncal": {"ruta": ruta, "uuid": troncal_id},
            "adicionales": extra
        });
        std::fs::write(&rutas.config, datos.to_string()).unwrap();
        ya_conectado(rutas, troncal_id, "casa");
    }

    /// Como si ese volumen ya se hubiera visto montado en la red `red`.
    fn ya_conectado(rutas: &RutasRed, id: &str, red: &str) {
        std::fs::create_dir_all(&rutas.carpeta_estado).unwrap();
        let estado = json!({"volumenes": {id: {"redes": [red]}}});
        std::fs::write(&rutas.estado, estado.to_string()).unwrap();
    }

    fn leer_volumenes(rutas: &RutasRed) -> Map<String, Value> {
        let texto = std::fs::read_to_string(&rutas.estado).unwrap();
        let doc: Value = serde_json::from_str(&texto).unwrap();
        doc["volumenes"].as_object().unwrap().clone()
    }

    #[test]
    fn sin_configuracion_no_hace_nada() {
        let (base, rutas) = rutas_temp("sin-config");
        let mut sis = DobleSistema::nuevo();
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "sale con 0"
        );
        assert!(!rutas.estado.exists(), "no crea estado.json");
        assert!(sis.montados.is_empty(), "no monta nada");
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn ya_montado_no_remonta_aunque_cambien_las_mayusculas() {
        let (base, rutas) = rutas_temp("montado-caja");
        let mut sis = DobleSistema::nuevo();
        sis.montajes_crudos.push(MOUNT_SMB.to_owned());
        escribir_config(
            &rutas,
            "red:smbfs://192.0.2.10/datosprueba",
            "/Volumes/DatosPrueba",
            &json!([]),
        );
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "pasada OK"
        );
        assert!(sis.montados.is_empty(), "no remonta");
        let vols = leer_volumenes(&rutas);
        assert_eq!(
            vols["red:smbfs://192.0.2.10/datosprueba"]["situacion"], "montado",
            "situación montado"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn desmontado_y_anfitrion_presente_lo_monta_y_avisa_si_difiere_ruta() {
        let (base, rutas) = rutas_temp("montar-aviso");
        let mut sis = DobleSistema::nuevo();
        escribir_config(
            &rutas,
            "red:smbfs://192.0.2.10/DatosPrueba",
            "/Volumes/OtraRuta",
            &json!([]),
        );
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "pasada OK"
        );
        assert_eq!(
            sis.montados,
            vec!["red:smbfs://192.0.2.10/DatosPrueba"],
            "montado una vez"
        );
        let vols = leer_volumenes(&rutas);
        let reg = &vols["red:smbfs://192.0.2.10/DatosPrueba"];
        assert_eq!(reg["situacion"], "montado", "estado montado");
        assert_eq!(
            reg["aviso"], "montado en /Volumes/DatosPrueba, Brida lo espera en /Volumes/OtraRuta",
            "aviso por ruta distinta"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn en_otra_red_no_se_monta_hasta_que_la_persona_lo_haga_una_vez() {
        let (base, rutas) = rutas_temp("otra-red");
        let id = "red:smbfs://192.0.2.10/DatosPrueba";
        let mut sis = DobleSistema::nuevo();
        let mut out = Vec::new();
        escribir_config(&rutas, id, "/Volumes/DatosPrueba", &json!([]));
        sis.red = "cafetería";
        for _ in 0..2 {
            let _ = pasada(&rutas, ModoPasada::Real, &mut sis, &mut out);
        }
        assert!(sis.montados.is_empty(), "no se monta");
        let vol = &leer_volumenes(&rutas)[id];
        assert_eq!(vol["situacion"], "otra_red");
        assert_eq!(vol["redes"], json!(["casa"]), "no la aprende sola");
        let log = std::fs::read_to_string(&rutas.registro).unwrap();
        assert_eq!(log.matches("en esta red").count(), 1, "se dice una vez");
        // La persona lo conecta desde el Finder y, al volver a esa red, ya se monta solo.
        sis.montajes_crudos.push(MOUNT_SMB.to_owned());
        let _ = pasada(&rutas, ModoPasada::Real, &mut sis, &mut out);
        sis.montajes_crudos.clear();
        let _ = pasada(&rutas, ModoPasada::Real, &mut sis, &mut out);
        assert_eq!(sis.montados, [id]);
        assert_eq!(
            leer_volumenes(&rutas)[id]["redes"],
            json!(["casa", "cafetería"])
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn fallo_espera_y_pausa_tras_tres_fallos_hasta_reconectar() {
        let (base, rutas) = rutas_temp("pausa-reconectar");
        let mut sis = DobleSistema::nuevo();
        sis.montar_ok = false;
        sis.montar_detalle = "denegado".to_owned();
        let mut out = Vec::new();
        escribir_config(
            &rutas,
            "red:smbfs://192.0.2.10/DatosPrueba",
            "/Volumes/DatosPrueba",
            &json!([]),
        );
        // Primer fallo -> espera 60 s.
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "primer fallo"
        );
        assert_eq!(sis.montados.len(), 1, "primer intento");
        // Inmediatamente después -> esperando sin reintentar.
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "espera"
        );
        assert_eq!(sis.montados.len(), 1, "en espera no reintenta");
        assert_eq!(
            leer_volumenes(&rutas)["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"],
            "esperando",
            "situación esperando"
        );
        // Segundo y tercer fallo sin espera.
        sis.esperas = [0, 0];
        sis.ahora = 2_000.0;
        for _ in 0..4 {
            assert_eq!(
                pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
                ExitCode::SUCCESS,
                "reintento"
            );
        }
        assert_eq!(sis.montados.len(), 3, "se detiene en MAX_FALLOS");
        assert_eq!(
            leer_volumenes(&rutas)["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"],
            "pausado",
            "pausado tras 3 fallos"
        );
        // Cable desconectado y reconectado -> reinicia contador y reintenta.
        sis.responde = false;
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "desconectado"
        );
        assert_eq!(
            leer_volumenes(&rutas)["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"],
            "sin_respuesta",
            "sin respuesta"
        );
        sis.responde = true;
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "reconectado"
        );
        assert_eq!(sis.montados.len(), 4, "vuelve a intentar al reconectar");
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn credenciales_en_identificador_se_descartan_sin_registrarse() {
        let (base, rutas) = rutas_temp("credenciales");
        let mut sis = DobleSistema::nuevo();
        escribir_config(
            &rutas,
            "red:smbfs://usuario:secreto@192.0.2.10/DatosPrueba",
            "/Volumes/DatosPrueba",
            &json!([]),
        );
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "credenciales descartadas"
        );
        assert!(sis.montados.is_empty(), "descartado");
        let log = std::fs::read_to_string(&rutas.registro).unwrap();
        let estado = std::fs::read_to_string(&rutas.estado).unwrap();
        assert!(
            !log.contains("secreto"),
            "el registro nunca guarda secretos"
        );
        assert!(
            !estado.contains("secreto"),
            "el estado nunca guarda secretos"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn analiza_nfs_webdav_y_url_con_forma_de_ruta() {
        let salida = format!(
            "/dev/disk3s1 on /System/Volumes/Data (apfs, local)\n\
             servidor:/exports/datos on /Volumes/datos (nfs, nodev)\n\
             {MOUNT_SMB}"
        );
        let lista = analizar_montajes(&salida);
        assert_eq!(lista.len(), 2, "descarta apfs local");
        assert_eq!(lista[0].tipo, TipoRed::Nfs, "nfs");
        assert_eq!(lista[0].host, "servidor", "host nfs");
        assert_eq!(lista[0].recurso, "exports/datos", "recurso nfs");
        let vol = VolumenRed {
            id: "red:smbfs://192.0.2.10/datosprueba".to_owned(),
            tipo: TipoRed::Smbfs,
            host: "192.0.2.10".to_owned(),
            puerto: Some(4450),
            recurso: "datosprueba".to_owned(),
            ruta: Some("/Volumes/DatosPrueba".to_owned()),
        };
        assert_eq!(
            url_montaje(&vol).as_deref(),
            Some("smb://192.0.2.10:4450/DatosPrueba"),
            "conserva las mayúsculas de la ruta y el puerto"
        );
    }

    #[test]
    fn modo_seco_informa_sin_montar_ni_escribir_estado_y_tcp_local_funciona() {
        let (base, rutas) = rutas_temp("seco-tcp");
        let oyente = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let puerto = oyente.local_addr().unwrap().port();
        let hilo = std::thread::spawn(move || {
            let _ = oyente.accept();
        });
        let id = format!("red:smbfs://127.0.0.1:{puerto}/DatosPrueba");
        escribir_config(&rutas, &id, "/Volumes/DatosPrueba", &json!([]));
        let conocida = redes::huella("tunel 127.0.0.1");
        ya_conectado(&rutas, &id, &conocida);
        let antes = std::fs::read(&rutas.estado).unwrap();
        let mut sis = SistemaReal;
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Seco, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "seco sale con 0"
        );
        hilo.join().unwrap();
        let texto = String::from_utf8(out).unwrap();
        assert_eq!(texto, format!("montaría {id}\n"), "imprime lo que montaría");
        assert_eq!(
            std::fs::read(&rutas.estado).unwrap(),
            antes,
            "en seco no escribe estado.json"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn deduplica_valida_puertos_webdav_y_rota_registro() {
        let (base, rutas) = rutas_temp("bordes");
        let mut sis = DobleSistema::nuevo();
        let datos = json!({
            "version": 1,
            "troncal": {"ruta": "/Volumes/W", "uuid": "red:webdav://192.0.2.10/Web"},
            "adicionales": [
                {"volumen": {"ruta": "/Volumes/W", "uuid": "red:webdav://192.0.2.10/web"}},
                {"volumen": {"ruta": "/Volumes/Mal", "uuid": "red:smbfs://192.0.2.10:0/Mal"}},
                {"volumen": {"ruta": "/Volumes/Mal2", "uuid": "red:smbfs://192.0.2.10:65536/Mal"}},
                {"volumen": {"ruta": "/Volumes/DatosPrueba", "uuid": "red:smbfs://192.0.2.10:445/DatosPrueba"}},
            ]
        });
        std::fs::write(&rutas.config, datos.to_string()).unwrap();
        // Sembramos un registro > 512 KiB para comprobar rotación.
        std::fs::create_dir_all(&rutas.carpeta_estado).unwrap();
        std::fs::write(&rutas.registro, "x".repeat(520 * 1024)).unwrap();
        sis.montajes_crudos.push(MOUNT_SMB.to_owned());
        let mut out = Vec::new();
        assert_eq!(
            pasada(&rutas, ModoPasada::Real, &mut sis, &mut out),
            ExitCode::SUCCESS,
            "pasada con bordes"
        );
        let vols = leer_volumenes(&rutas);
        assert_eq!(
            vols.len(),
            2,
            "deduplica webdav y descarta puertos inválidos"
        );
        assert_eq!(
            vols["red:webdav://192.0.2.10/Web"]["situacion"], "sin_montaje_automatico",
            "webdav sin montaje automático"
        );
        assert_eq!(
            vols["red:smbfs://192.0.2.10:445/DatosPrueba"]["situacion"], "montado",
            "puerto explícito reconocido"
        );
        assert!(
            rutas.carpeta_estado.join("brida-red.log.1").exists(),
            "el registro grande rota a .1"
        );
        assert_eq!(
            sis.sondas,
            [("192.0.2.10".to_owned(), 445)],
            "solo se sondea el montado, para aprender su red"
        );
        std::fs::remove_dir_all(base).unwrap();
    }
}
