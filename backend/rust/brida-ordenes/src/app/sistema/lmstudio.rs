//! LM Studio (Bionic) como motor externo secundario (`lmstudio.py`): su fila de `motores`, solo si
//! está instalado. Solo lee: la carpeta de estado, el `Info.plist` de la app y `/v1/models` en
//! 127.0.0.1. No arranca nada ni abre la app.
//!
//! Lo que el original no atrapa al consultar el servidor (una línea de estado rota, una lectura
//! incompleta) deja la lista sin su fila; lo que solo él reproduce (una redirección, un cuerpo que
//! no es UTF-8, un `plist` que no se lee igual) se deriva.

use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, idioma, json_py, montajes, util};
use serde_json::{Map, Value, json};

use super::situacion;
use crate::app::estado_app::servicio::con_proxy;
use crate::modelos_control::menu::{
    FallaHttp, juntar_trozos, particion, pedir_crudo_detalle, trozos,
};
use crate::py;

/// `RAIZ_POR_DEFECTO`.
const RAIZ_POR_DEFECTO: &str = "~/.lmstudio";
/// `PUERTO_POR_DEFECTO`.
const PUERTO_POR_DEFECTO: i64 = 1234;
/// `TIEMPO_CONSULTA`.
const TIEMPO_CONSULTA: Duration = Duration::from_millis(600);
/// Lo que lee `respuesta.read(1_000_000)`.
const TOPE_CUERPO: usize = 1_000_000;
/// `APPS_CONOCIDAS`, en su orden.
const APPS_CONOCIDAS: [&str; 4] = [
    "/Applications/LM Studio.app",
    "/Applications/Bionic.app",
    "~/Applications/LM Studio.app",
    "~/Applications/Bionic.app",
];
const ORIGEN: &str = "https://lmstudio.ai";
const AVISO_INSTALACION: &str =
    "Brida solo lo detecta: LM Studio se instala y se actualiza desde su aplicación.";
const SIN_CONEXION: &str = "No se pudo conectar con el servidor de LM Studio.";

/// Por qué no hay detalle: el original lanza algo que `motores` atrapa (sin fila), o solo él
/// resuelve igual.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Corte {
    Lanza,
    Derivar,
}

impl From<Fallo> for Corte {
    fn from(_: Fallo) -> Self {
        Self::Derivar
    }
}

type Paso<T> = Result<T, Corte>;

/// Un `ErrorLMStudio` de la consulta: `apagado` o `conexion`, con su mensaje.
#[derive(Debug, PartialEq, Eq)]
enum ErrorConsulta {
    Apagado,
    Conexion(String),
}

/// `estado()`: lo que el original publica de LM Studio.
#[derive(Debug, PartialEq)]
struct Detalle {
    instalado: bool,
    app: Option<String>,
    version: Option<String>,
    puerto: i64,
    modelos_dir: String,
    aviso_configuracion: Option<String>,
    en_troncal: bool,
    modelos: Vec<String>,
    estado: &'static str,
    mensaje: String,
}

/// Lo que se mira en disco, con las rutas resueltas como el original.
struct Lector<'a> {
    rutas: &'a RutasBrida,
}

impl Lector<'_> {
    /// `_raiz()`: `LMSTUDIO_HOME` o `~/.lmstudio`, absoluta.
    fn raiz(&self) -> String {
        let entorno = self.rutas.entorno();
        let valor = entorno
            .var_no_vacia("LMSTUDIO_HOME")
            .unwrap_or(RAIZ_POR_DEFECTO);
        entorno.absoluta(&entorno.expandir(valor))
    }

    /// `_real(ruta)`: `realpath`, salvo en un almacenamiento que no responde (ahí, `abspath`).
    fn real(&self, ruta: &str) -> String {
        let entorno = self.rutas.entorno();
        if montajes::inaccesible(ruta, entorno.home_para_expandir(), entorno.cwd()) {
            entorno.absoluta(ruta)
        } else {
            util::realpath(ruta)
        }
    }

    /// `_app_desde_ruta(ruta)`: del ejecutable al bundle `.app` que lo contiene.
    fn app_desde_ruta(&self, ruta: Option<&Value>) -> Paso<Option<String>> {
        let Some(Value::String(ruta)) = ruta else {
            return Ok(None);
        };
        if !ruta.starts_with('/') {
            return Ok(None);
        }
        let mut actual = util::directorio(ruta);
        while !actual.is_empty() && actual != "/" {
            // `endswith(".app")` distingue mayúsculas, como el original.
            if actual.as_bytes().ends_with(b".app") && es_directorio(&actual) {
                return Ok(Some(self.real(&actual)));
            }
            let siguiente = util::directorio(&actual);
            if siguiente == actual {
                // `//`: el original no sale nunca del bucle.
                return Err(Corte::Derivar);
            }
            actual = siguiente;
        }
        Ok(None)
    }

    /// `app_instalada(raiz)`: el bundle de `app-install-location.json` o el primero de las
    /// apps conocidas.
    fn app_instalada(&self, raiz: &str) -> Paso<Option<String>> {
        let ubicacion = py::leer_json(&format!("{raiz}/.internal/app-install-location.json"))?;
        if let Some(Value::Object(ubicacion)) = &ubicacion
            && let Some(app) = self.app_desde_ruta(ubicacion.get("path"))?
        {
            return Ok(Some(app));
        }
        let entorno = self.rutas.entorno();
        Ok(APPS_CONOCIDAS
            .iter()
            .map(|c| self.real(&entorno.expandir(c)))
            .find(|r| es_directorio(r)))
    }

    /// `puerto_servidor(raiz)`: el de `http-server-config.json` si está entre 1024 y 65535.
    fn puerto_servidor(raiz: &str) -> Paso<i64> {
        let config = py::leer_json(&format!("{raiz}/.internal/http-server-config.json"))?;
        let Some(Value::Object(config)) = config else {
            return Ok(PUERTO_POR_DEFECTO);
        };
        let valor = entero(config.get("port"))?.unwrap_or(0);
        Ok(if (1024..=65535).contains(&valor) {
            valor
        } else {
            PUERTO_POR_DEFECTO
        })
    }

    /// `_config_carpeta(raiz)`: `(ruta configurada, formato roto)`.
    fn config_carpeta(&self, raiz: &str) -> Paso<(Option<String>, bool)> {
        let mut roto = false;
        for nombre in ["models-dir.json", "models_dir.json"] {
            let ruta = format!("{raiz}/.internal/{nombre}");
            if std::fs::metadata(&ruta).is_err() {
                continue;
            }
            let Some(Value::Object(config)) = py::leer_json(&ruta)? else {
                roto = true;
                continue;
            };
            for clave in ["path", "ruta", "models_dir"] {
                if let Some(Value::String(valor)) = config.get(clave) {
                    let limpio = valor.trim_matches(py::espacio);
                    if !limpio.is_empty() {
                        return Ok((Some(self.rutas.entorno().expandir(limpio)), false));
                    }
                }
            }
            roto = true;
        }
        Ok((None, roto))
    }

    /// `resuelve_modelos(raiz)`: `(ruta, aviso)` de la carpeta de modelos.
    fn resuelve_modelos(&self, raiz: &str) -> Paso<(String, Option<String>)> {
        let predeterminada = format!("{raiz}/models");
        let (configurada, roto) = self.config_carpeta(raiz)?;
        let valor = configurada.unwrap_or_else(|| predeterminada.clone());
        let colgante = std::fs::symlink_metadata(&valor).is_ok_and(|m| m.file_type().is_symlink())
            && std::fs::metadata(&valor).is_err();
        let aviso = if roto {
            Some(format!(
                "LM Studio cambió el formato de su configuración de la carpeta de modelos y Brida no \
                 pudo leerlo. Usa la carpeta predeterminada {}; no se rompe nada: abre LM Studio y \
                 vuelve a elegir la carpeta si quieres otra.",
                self.real(&predeterminada)
            ))
        } else if colgante {
            Some(format!(
                "La carpeta de modelos de LM Studio ({}) es un enlace colgante: su destino no existe. \
                 Brida no inventa modelos ahí; vuelve a elegir la carpeta en LM Studio.",
                self.real(&valor)
            ))
        } else {
            None
        };
        Ok((self.real(&valor), aviso))
    }

    /// `en_troncal(ruta, rutas.NVME)`.
    fn en_troncal(&self, ruta: &str) -> bool {
        let troncal = self.rutas.nvme();
        if troncal.is_empty() {
            return false;
        }
        let base = self.real(&self.rutas.entorno().expandir(troncal));
        if base.is_empty() {
            return false;
        }
        let destino = self.real(ruta);
        destino == base || destino.starts_with(&format!("{base}/"))
    }
}

/// `fila(estado(troncal=rutas.NVME), ahora=…)`: la fila de `motores` del motor externo, o
/// `None` si LM Studio no está instalado o el original lanza al consultarlo.
pub(super) fn fila(rutas: &RutasBrida, ahora: &str) -> Result<Option<Value>, Fallo> {
    match estado(rutas) {
        Ok(d) if d.instalado => Ok(Some(fila_de(&d, ahora, idioma::resolver(rutas.entorno())))),
        Ok(_) | Err(Corte::Lanza) => Ok(None),
        Err(Corte::Derivar) => Err(Fallo::Original),
    }
}

/// `estado()`.
fn estado(rutas: &RutasBrida) -> Paso<Detalle> {
    let lector = Lector { rutas };
    let raiz = lector.raiz();
    let app = lector.app_instalada(&raiz)?;
    let instalado = es_directorio(&raiz) || app.is_some();
    let (modelos_dir, aviso_configuracion) = lector.resuelve_modelos(&raiz)?;
    let version = match &app {
        Some(app) => version(app)?,
        None => None,
    };
    let puerto = Lector::puerto_servidor(&raiz)?;
    let en_troncal = lector.en_troncal(&modelos_dir);
    let mut detalle = Detalle {
        instalado,
        app,
        version,
        puerto,
        modelos_dir,
        aviso_configuracion,
        en_troncal,
        modelos: Vec::new(),
        estado: "no instalado",
        mensaje: "LM Studio no está instalado en este Mac.".to_owned(),
    };
    if !instalado {
        return Ok(detalle);
    }
    match modelos(puerto)? {
        Err(ErrorConsulta::Apagado) => {
            detalle.estado = "apagado";
            "LM Studio está apagado. Brida no lo arranca por su cuenta: ábrelo tú si quieres \
             usarlo."
                .clone_into(&mut detalle.mensaje);
        }
        Err(ErrorConsulta::Conexion(mensaje)) => {
            detalle.estado = "error de conexión";
            detalle.mensaje = format!("Error de conexión con LM Studio: {mensaje}");
        }
        Ok(nombres) if nombres.is_empty() => {
            detalle.estado = "sin modelos";
            "LM Studio está en marcha, pero no tiene ningún modelo disponible. Descarga uno en su \
             aplicación."
                .clone_into(&mut detalle.mensaje);
        }
        Ok(nombres) => {
            let cuantos = if nombres.len() == 1 {
                "1 modelo disponible".to_owned()
            } else {
                format!("{} modelos disponibles", nombres.len())
            };
            detalle.estado = "en marcha";
            detalle.mensaje = format!("En marcha con {cuantos}.");
            detalle.modelos = nombres;
        }
    }
    Ok(detalle)
}

/// `version(app)`: `CFBundleShortVersionString` del `Info.plist` (XML o binario).
fn version(app: &str) -> Paso<Option<String>> {
    let Ok(datos) = std::fs::read(format!("{app}/Contents/Info.plist")) else {
        return Ok(None);
    };
    let leido = if datos.starts_with(b"bplist00") {
        plist::Value::from_reader(std::io::Cursor::new(&datos))
    } else if datos.starts_with(b"<?xml") || datos.starts_with(b"<plist") {
        plist::Value::from_reader_xml(std::io::Cursor::new(&datos))
    } else if datos.starts_with(b"\xef\xbb\xbf")
        || datos.starts_with(b"\xfe\xff")
        || datos.starts_with(b"\xff\xfe")
    {
        // Con BOM, `plistlib` aún puede reconocerlo.
        return Err(Corte::Derivar);
    } else {
        // `InvalidFileException`.
        return Ok(None);
    };
    // Un `plist` que no se lee: `plistlib` lanza unas veces `InvalidFileException` (atrapada) y
    // otras `ExpatError` (no); solo el original sabe cuál.
    let plist::Value::Dictionary(raiz) = leido.map_err(|_| Corte::Derivar)? else {
        return Ok(None);
    };
    let texto = match raiz.get("CFBundleShortVersionString") {
        Some(plist::Value::String(t)) => t.clone(),
        Some(plist::Value::Integer(n)) => n.to_string(),
        Some(plist::Value::Real(r)) => py::real(*r),
        Some(plist::Value::Boolean(b)) => if *b { "True" } else { "False" }.to_owned(),
        _ => return Ok(None),
    };
    // `expat` normaliza los retornos de carro; el lector de Rust quizá no.
    if texto.contains('\r') {
        return Err(Corte::Derivar);
    }
    Ok((!texto.trim_matches(py::espacio).is_empty()).then_some(texto))
}

/// `modelos(puerto)`: los modelos que anuncia `/v1/models`, o el `ErrorLMStudio` que da.
fn modelos(puerto: i64) -> Paso<Result<Vec<String>, ErrorConsulta>> {
    let puerto = u16::try_from(puerto).map_err(|_| Corte::Derivar)?;
    if con_proxy() {
        return Err(Corte::Derivar);
    }
    let crudo = match pedir_crudo_detalle(puerto, "/v1/models", TIEMPO_CONSULTA) {
        Ok(crudo) => crudo,
        Err(
            FallaHttp::Rechazada
            | FallaHttp::Vacia
            | FallaHttp::AlRecibir(std::io::ErrorKind::ConnectionReset),
        ) => return Ok(Err(ErrorConsulta::Apagado)),
        Err(FallaHttp::AlConectar | FallaHttp::AlEnviar | FallaHttp::AlRecibir(_)) => {
            return Ok(Err(ErrorConsulta::Conexion(SIN_CONEXION.to_owned())));
        }
        Err(FallaHttp::AMedias) => return Err(Corte::Derivar),
    };
    let (codigo, cuerpo) = respuesta(&crudo)?;
    match codigo {
        200 => {}
        201..=299 => {
            return Ok(Err(ErrorConsulta::Conexion(
                "El servidor de LM Studio no respondió correctamente.".to_owned(),
            )));
        }
        400..=999 => {
            return Ok(Err(ErrorConsulta::Conexion(format!(
                "El servidor de LM Studio respondió con un error HTTP {codigo}."
            ))));
        }
        // Las provisionales y las redirecciones las sigue `urllib`.
        _ => return Err(Corte::Derivar),
    }
    if cuerpo.len() > TOPE_CUERPO {
        return Err(Corte::Derivar);
    }
    let no_json = || {
        Ok(Err(ErrorConsulta::Conexion(
            "El servidor de LM Studio devolvió una respuesta que no es JSON.".to_owned(),
        )))
    };
    // `json.loads(bytes)` detecta UTF-16 y UTF-32 por los nulos del principio.
    if cuerpo.iter().take(4).any(|b| *b == 0)
        || cuerpo.starts_with(b"\xfe\xff")
        || cuerpo.starts_with(b"\xff\xfe")
    {
        return Err(Corte::Derivar);
    }
    let cuerpo = cuerpo.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&cuerpo);
    let texto = std::str::from_utf8(cuerpo).map_err(|_| Corte::Derivar)?;
    let Some(datos) = json_py::cargar(texto)? else {
        return no_json();
    };
    Ok(modelos_de(&datos))
}

/// El código y el cuerpo de una respuesta HTTP/1.x completa; lo que `http.client` no leería igual
/// se deriva y lo que hace lanzar sin atrapar (una línea de estado rota, un cuerpo incompleto) deja
/// la lista sin fila.
fn respuesta(crudo: &[u8]) -> Paso<(u16, Vec<u8>)> {
    if !crudo.windows(4).any(|w| w == b"\r\n\r\n") {
        return Err(Corte::Derivar);
    }
    let (cabecera, cuerpo) = particion(crudo, b"\r\n\r\n");
    let lineas = trozos(cabecera, b"\r\n");
    let estado = lineas.first().copied().unwrap_or_default();
    let mut partes = estado.splitn(3, |b| *b == b' ');
    let (Some(version), Some(codigo)) = (partes.next(), partes.next()) else {
        return Err(Corte::Lanza);
    };
    if !version.starts_with(b"HTTP/1.")
        || codigo.len() != 3
        || !codigo.iter().all(u8::is_ascii_digit)
    {
        return Err(Corte::Derivar);
    }
    let codigo: u16 = std::str::from_utf8(codigo)
        .ok()
        .and_then(|c| c.parse().ok())
        .ok_or(Corte::Derivar)?;
    let cabecera_de = |nombre: &[u8]| {
        lineas.iter().skip(1).find_map(|l| {
            let (k, v) = particion(l, b":");
            k.eq_ignore_ascii_case(nombre).then(|| v.trim_ascii())
        })
    };
    let cuerpo =
        if cabecera_de(b"transfer-encoding").is_some_and(|v| v.eq_ignore_ascii_case(b"chunked")) {
            juntar_trozos(cuerpo)?.ok_or(Corte::Derivar)?
        } else if let Some(largo) = cabecera_de(b"content-length") {
            let largo: usize = std::str::from_utf8(largo)
                .ok()
                .and_then(|l| l.parse().ok())
                .ok_or(Corte::Derivar)?;
            if cuerpo.len() < largo {
                // `IncompleteRead`, que no se atrapa.
                return Err(Corte::Derivar);
            }
            cuerpo[..largo].to_vec()
        } else {
            cuerpo.to_vec()
        };
    Ok((codigo, cuerpo))
}

/// `_modelos_de(datos)`: los ids de `data` (o `models`), sin vacíos ni repetidos, ordenados.
fn modelos_de(datos: &Value) -> Result<Vec<String>, ErrorConsulta> {
    let Value::Object(datos) = datos else {
        return Err(ErrorConsulta::Conexion(
            "El servidor de LM Studio devolvió una respuesta inesperada.".to_owned(),
        ));
    };
    let lista = match datos.get("data") {
        None | Some(Value::Null) => datos.get("models"),
        otra => otra,
    };
    let Some(Value::Array(lista)) = lista else {
        return Err(ErrorConsulta::Conexion(
            "El servidor de LM Studio no devolvió una lista de modelos.".to_owned(),
        ));
    };
    let mut vistos: Vec<String> = Vec::new();
    for elemento in lista {
        let Value::Object(elemento) = elemento else {
            continue;
        };
        let ident = match elemento.get("id") {
            v if json_py::verdadero(v) => v,
            _ => elemento.get("name"),
        };
        let Some(Value::String(ident)) = ident else {
            continue;
        };
        let limpio = ident.trim_matches(py::espacio);
        if !limpio.is_empty() && !vistos.iter().any(|v| v == limpio) {
            vistos.push(limpio.to_owned());
        }
    }
    vistos.sort();
    Ok(vistos)
}

/// La fila con la forma que ya consume la App.
fn fila_de(d: &Detalle, ahora: &str, codigo: &str) -> Value {
    let (situacion, porque) = situacion::de_externo(d.estado, codigo);
    let modelos: Vec<Value> = d
        .modelos
        .iter()
        .map(|id| {
            json!({"id": id, "nombre": id, "modalidad": "texto", "modalidades": ["texto"],
                   "vision": false, "fuente": "lmstudio"})
        })
        .collect();
    let estado_servicio = if d.mensaje.trim_matches(py::espacio).is_empty() {
        d.estado.to_owned()
    } else {
        format!("{} · {}", d.estado, d.mensaje.trim_matches(py::espacio))
    };
    let aviso_almacenamiento = (d.instalado && !d.en_troncal).then(|| {
        let ruta = if d.modelos_dir.is_empty() {
            "su carpeta de modelos"
        } else {
            &d.modelos_dir
        };
        format!(
            "LM Studio guarda sus modelos en {ruta}, en el disco interno del Mac. Apunta esa carpeta \
             al almacenamiento troncal con la guía de Almacenamiento de Brida; Brida no mueve los pesos."
        )
    });
    let aviso_abrir = format!(
        "Abre LM Studio (Bionic) y su servidor en 127.0.0.1:{}. Brida no lo abre ni lo arranca por \
         su cuenta.",
        d.puerto
    );
    let mut fila = Map::new();
    for (clave, valor) in [
        ("id", json!("lmstudio")),
        ("version_instalada", json!(d.version)),
        ("version_disponible", Value::Null),
        ("origen_oficial", json!(ORIGEN)),
        ("sha256", Value::Null),
        ("estado", json!(d.estado)),
        ("situacion", json!(situacion)),
        ("situacion_detalle", json!(porque)),
        ("estado_servicio", json!(estado_servicio)),
        ("salud", Value::Null),
        ("modelos_compatibles", json!(d.modelos)),
        ("modalidades", json!(["texto"])),
        ("tipo", json!("motor")),
        ("alias", json!([])),
        ("modelos", Value::Array(modelos)),
        ("modelos_conocidos", json!([])),
        ("canal", json!("estable")),
        ("canal_motivo", Value::Null),
        ("motivo_fijacion", Value::Null),
        ("modelos_en_version_anterior", json!([])),
        ("verificacion", Value::Null),
        ("comprobado", json!(ahora)),
        ("actualizacion_pendiente", Value::Null),
        ("instalable", json!(false)),
        ("motivo_no_instalable", json!(AVISO_INSTALACION)),
        ("gestion", json!("servicio-externo")),
        ("externo", json!(true)),
        ("modelos_dir", json!(d.modelos_dir)),
        ("modelos_en_troncal", json!(d.en_troncal)),
        ("app_ruta", json!(d.app)),
        ("aviso_almacenamiento", json!(aviso_almacenamiento)),
        ("aviso_configuracion", json!(d.aviso_configuracion)),
        ("aviso_abrir", json!(aviso_abrir)),
        (
            "abrir_app",
            json!(d.app.as_deref().is_some_and(|a| !a.is_empty())),
        ),
        ("mensaje", json!(d.mensaje)),
    ] {
        fila.insert(clave.to_owned(), valor);
    }
    Value::Object(fila)
}

/// `int(valor)` sin lanzar fuera del `try`: `None` donde lanza `TypeError` o `ValueError`. Un
/// texto con cifras que no son ASCII se deriva.
fn entero(valor: Option<&Value>) -> Paso<Option<i64>> {
    match valor {
        Some(Value::Bool(b)) => Ok(Some(i64::from(*b))),
        Some(Value::Number(n)) => match (n.as_i64(), n.as_f64()) {
            (Some(i), _) => Ok(Some(i)),
            (None, Some(f)) if f.is_finite() && f.abs() < 9.0e15 => {
                Ok(format!("{:.0}", f.trunc()).parse().ok())
            }
            // Un entero que no cabe en 64 bits queda fuera de rango, como en el original.
            (None, Some(f)) if f.is_finite() => Ok(Some(i64::MAX)),
            _ => Err(Corte::Derivar),
        },
        Some(Value::String(t)) => {
            let t = t.trim_matches(py::espacio);
            if !t.is_ascii() {
                return Err(Corte::Derivar);
            }
            let cifras = t.strip_prefix(['+', '-']).unwrap_or(t);
            let valido = !cifras.is_empty()
                && !cifras.starts_with('_')
                && !cifras.ends_with('_')
                && !cifras.contains("__")
                && cifras.bytes().all(|b| b.is_ascii_digit() || b == b'_');
            if !valido {
                return Ok(None);
            }
            let limpio: String = t.chars().filter(|c| *c != '_').collect();
            // Un entero enorme sigue siendo un entero: fuera de rango.
            Ok(Some(limpio.parse().unwrap_or(i64::MAX)))
        }
        _ => Ok(None),
    }
}

/// `os.path.isdir(ruta)`.
fn es_directorio(ruta: &str) -> bool {
    std::fs::metadata(ruta).is_ok_and(|m| m.is_dir())
}

#[cfg(test)]
mod pruebas {
    use std::io::{Read as _, Write as _};
    use std::net::TcpListener;

    use super::*;

    /// Un servidor de una sola respuesta en un puerto efímero de 127.0.0.1.
    fn servir(respuesta: &'static [u8]) -> i64 {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("un puerto libre");
        let puerto = escucha.local_addr().expect("su dirección").port();
        std::thread::spawn(move || {
            if let Ok((mut conexion, _)) = escucha.accept() {
                let mut peticion = [0; 1024];
                let _ = conexion.read(&mut peticion);
                let _ = conexion.write_all(respuesta);
            }
        });
        i64::from(puerto)
    }

    /// Un puerto en el que no escucha nadie.
    fn libre() -> i64 {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("un puerto libre");
        i64::from(escucha.local_addr().expect("su dirección").port())
    }

    #[test]
    fn la_consulta_de_modelos_como_urllib() {
        let lista = servir(
            b"HTTP/1.1 200 OK\r\nContent-Length: 56\r\n\r\n{\"data\": [{\"id\": \" b \"}, {\"name\": \"a\"}, {\"id\": \"b\"}, 3]}",
        );
        assert_eq!(modelos(lista), Ok(Ok(vec!["a".to_owned(), "b".to_owned()])));
        assert_eq!(modelos(libre()), Ok(Err(ErrorConsulta::Apagado)));
        let error = servir(b"HTTP/1.1 503 No\r\nContent-Length: 0\r\n\r\n");
        assert_eq!(
            modelos(error),
            Ok(Err(ErrorConsulta::Conexion(
                "El servidor de LM Studio respondió con un error HTTP 503.".to_owned()
            )))
        );
        let otro = servir(b"HTTP/1.1 204 Nada\r\n\r\n");
        assert!(matches!(modelos(otro), Ok(Err(ErrorConsulta::Conexion(_)))));
        let texto = servir(b"HTTP/1.1 200 OK\r\n\r\nno es json");
        assert_eq!(
            modelos(texto),
            Ok(Err(ErrorConsulta::Conexion(
                "El servidor de LM Studio devolvió una respuesta que no es JSON.".to_owned()
            )))
        );
        let sin_lista = servir(b"HTTP/1.1 200 OK\r\n\r\n{\"data\": 1}");
        assert!(matches!(
            modelos(sin_lista),
            Ok(Err(ErrorConsulta::Conexion(_)))
        ));
        let redirige = servir(b"HTTP/1.1 302 Found\r\nLocation: /x\r\n\r\n");
        assert_eq!(modelos(redirige), Err(Corte::Derivar));
        let cierra = servir(b"");
        assert_eq!(modelos(cierra), Ok(Err(ErrorConsulta::Apagado)));
    }

    #[test]
    fn el_puerto_como_int_de_python() {
        let caso = |v: Value| entero(Some(&v));
        assert_eq!(caso(json!(" 1_234 ")), Ok(Some(1234)));
        assert_eq!(caso(json!("12a")), Ok(None));
        assert_eq!(caso(json!(true)), Ok(Some(1)));
        assert_eq!(caso(json!(2048.9)), Ok(Some(2048)));
        assert_eq!(caso(json!([1])), Ok(None));
        assert_eq!(caso(json!("١٢٣٤")), Err(Corte::Derivar));
    }

    #[test]
    fn sin_carpeta_ni_app_no_hay_fila() {
        let d = Detalle {
            instalado: false,
            app: None,
            version: None,
            puerto: 1234,
            modelos_dir: "/x/models".to_owned(),
            aviso_configuracion: None,
            en_troncal: false,
            modelos: Vec::new(),
            estado: "no instalado",
            mensaje: String::new(),
        };
        assert!(!d.instalado);
        let fila = fila_de(&d, "t", "es");
        assert_eq!(fila["aviso_almacenamiento"], Value::Null);
        assert_eq!(fila["abrir_app"], json!(false));
    }
}
