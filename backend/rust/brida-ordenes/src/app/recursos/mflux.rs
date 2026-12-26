//! `motor_mflux.capacidades` y `pila_lora`: qué órdenes del `MFLUX` instalado honran `--lora`,
//! según su propio `mflux-capabilities`. La respuesta se guarda en `mflux-capacidades.json`,
//! ligada al binario y a la versión: una verificada vale mientras no cambien y un fallo se
//! recuerda cinco minutos.
//!
//! Todo lo que obliga a derivar se decide antes de lanzar la sonda (la identidad del binario, si
//! el sistema lo ejecutaría y la caché de partida). Después solo puede derivar una respuesta que
//! únicamente lee el original (`NaN`, números enormes…), y para entonces lo único hecho son las
//! carpetas de la sonda, que el original crea igual.

use std::collections::{BTreeMap, BTreeSet};
use std::io::Read as _;
use std::os::unix::fs::MetadataExt as _;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use brida_nucleo::motores::deteccion;
use brida_nucleo::{Plazo, RutasBrida, Terminado, json_py, util};
use serde_json::{Map, Value, json};

use super::super::recursos_locales::{Corte, Paso};
use crate::py;

/// `motor_mflux.ORDEN_POR_DEFECTO`.
const ORDEN_POR_DEFECTO: &str = "mflux-generate";
/// `motor_mflux.ORDEN_LORA`.
const ORDEN_LORA: &str = "--lora";
/// `motor_mflux.ARCHIVO_CAPACIDADES`.
const ARCHIVO_CAPACIDADES: &str = "mflux-capacidades.json";
/// `motor_mflux.SONDA_TIMEOUT_S`.
const SONDA_TIMEOUT_S: u64 = 120;
/// `motor_mflux.CAPACIDADES_FALLO_TTL_S`.
const CAPACIDADES_FALLO_TTL_S: f64 = 300.0;
const SIN_BINARIO: &str = "mflux-capabilities no está junto al binario de MFLUX";

/// Cómo se lanza la sonda: el binario, su entorno y el plazo. En las pruebas se cambia por un
/// doble.
pub(super) type Lanzador =
    fn(&str, &BTreeMap<String, String>, Duration) -> Result<Option<Terminado>, Plazo>;

/// El lanzador de verdad: `subprocess.run([binario, "--format", "json"], env=entorno,
/// stdin=DEVNULL, capture_output=True, timeout=plazo)`.
pub(super) fn lanzar(
    binario: &str,
    entorno: &BTreeMap<String, String>,
    plazo: Duration,
) -> Result<Option<Terminado>, Plazo> {
    brida_nucleo::con_plazo(
        Command::new(binario)
            .args(["--format", "json"])
            .env_clear()
            .envs(entorno)
            .stdin(Stdio::null()),
        plazo,
    )
}

/// La sonda de `MFLUX` ya preparada: dónde está `mflux-capabilities` y su identidad.
pub(super) struct Sonda<'a> {
    rutas: &'a RutasBrida,
    binario: Option<Binario>,
    lanzar: Lanzador,
}

/// `mflux-capabilities` junto al binario de `MFLUX`.
struct Binario {
    ruta: String,
    /// `_identidad(binario)`: `realpath|tamaño|mtime entero|versión`.
    clave: String,
    /// Si el sistema lo ejecutaría: un `#!` o un Mach-O. Lo demás es `ENOEXEC` en `Popen`.
    ejecutable: bool,
}

/// Lo que `capacidades(orden)` devuelve y `pila_lora` usa.
struct Capacidad {
    verificada: bool,
    version: Value,
    opciones: Value,
    motivo: Value,
}

impl<'a> Sonda<'a> {
    /// `_binario_capacidades()` y `_identidad(binario)`, con `mflux` el binario de `MFLUX`
    /// instalado. Una fecha anterior a 1970 o un binario que no se puede leer derivan.
    pub(super) fn preparar(
        rutas: &'a RutasBrida,
        registro: &Map<String, Value>,
        mflux: Option<&str>,
        lanzar: Lanzador,
    ) -> Result<Self, Corte> {
        let binario = match mflux {
            Some(base) => {
                let carpeta = Path::new(base).parent().unwrap_or_else(|| Path::new(""));
                let ruta = carpeta.join("mflux-capabilities");
                if util::es_ejecutable(&ruta) {
                    Some(Binario::de(
                        rutas,
                        registro,
                        ruta.to_string_lossy().into_owned(),
                    )?)
                } else {
                    None
                }
            }
            None => None,
        };
        Ok(Self {
            rutas,
            binario,
            lanzar,
        })
    }

    /// `motor_mflux.pila_lora(plantillas)`: las órdenes con `LoRA` y si las honran. Devuelve
    /// `aplica_lora` y la ficha publicada (`estado`, `ordenes`, `version`, `motivo`).
    pub(super) fn pila_lora(
        &self,
        todas: &[Map<String, Value>],
    ) -> Paso<(bool, Map<String, Value>)> {
        let mut por_orden: BTreeMap<String, Vec<String>> = BTreeMap::new();
        for p in todas {
            if p.get("motor") != Some(&json!("mflux")) || !json_py::verdadero(p.get("admite_loras"))
            {
                continue;
            }
            let orden = match p.get("binario") {
                v if !json_py::verdadero(v) => ORDEN_POR_DEFECTO.to_owned(),
                Some(Value::String(orden)) => orden.clone(),
                _ => return Err(Corte::Derivar),
            };
            let etiqueta = format!(
                "{}@v{}",
                p.get("id").and_then(Value::as_str).ok_or(Corte::Derivar)?,
                p.get("version").ok_or(Corte::Derivar)?
            );
            por_orden.entry(orden).or_default().push(etiqueta);
        }
        let mut pila = Map::new();
        if por_orden.is_empty() {
            pila.insert("estado".to_owned(), json!("sin_plantillas"));
            pila.insert("ordenes".to_owned(), json!({}));
            pila.insert("version".to_owned(), Value::Null);
            pila.insert(
                "motivo".to_owned(),
                json!("ninguna plantilla de MFLUX declara LoRA"),
            );
            return Ok((false, pila));
        }
        // `capacidades` lanza `ValueError` con una orden que no es de MFLUX: el original lo
        // publicaría como error a mitad de la pila, quizá tras alguna sonda. Se deriva antes.
        if !por_orden.keys().all(|o| orden_valida(o)) {
            return Err(Corte::Derivar);
        }
        let mut ordenes = Map::new();
        let (mut version, mut compatibles, mut sin_verificar) = (Value::Null, 0, 0);
        let mut motivos = Vec::new();
        for (orden, mut plantillas) in por_orden {
            plantillas.sort();
            let cap = self.capacidades(&orden)?;
            let ficha = if cap.verificada {
                let Value::Object(opciones) = &cap.opciones else {
                    return Err(Corte::Excepcion("AttributeError"));
                };
                let honra = opciones.get(ORDEN_LORA) == Some(&json!("honored"));
                compatibles += usize::from(honra);
                if !json_py::verdadero(Some(&version)) {
                    version = cap.version.clone();
                }
                json!({"estado": "verificada", "honra": honra, "plantillas": plantillas,
                       "motivo": cap.motivo})
            } else {
                sin_verificar += 1;
                motivos.push(if json_py::verdadero(Some(&cap.motivo)) {
                    cap.motivo.clone()
                } else {
                    json!("sin comprobar")
                });
                json!({"estado": "sin_verificar", "honra": null, "plantillas": plantillas,
                       "motivo": cap.motivo})
            };
            ordenes.insert(orden, ficha);
        }
        let (estado, motivo) = if compatibles > 0 {
            ("verificada", Value::Null)
        } else if sin_verificar == 0 {
            (
                "incompatible",
                json!("ninguna orden de MFLUX con LoRA honra --lora"),
            )
        } else {
            ("sin_verificar", Value::String(unir_motivos(&motivos)?))
        };
        pila.insert("estado".to_owned(), json!(estado));
        pila.insert("ordenes".to_owned(), Value::Object(ordenes));
        pila.insert("version".to_owned(), version);
        pila.insert("motivo".to_owned(), motivo);
        Ok((estado != "incompatible", pila))
    }

    /// `capacidades(orden)`: lee la caché en cada llamada, como el original, y solo pregunta al
    /// binario si no hay una respuesta vigente para él.
    fn capacidades(&self, orden: &str) -> Paso<Capacidad> {
        let sin = |motivo: Value| Capacidad {
            verificada: false,
            version: Value::Null,
            opciones: json!({}),
            motivo,
        };
        let Some(binario) = &self.binario else {
            return Ok(sin(json!(SIN_BINARIO)));
        };
        let ruta = self.rutas.estado(ARCHIVO_CAPACIDADES);
        let cache = match py::leer_json(&ruta)? {
            Some(Value::Object(cache)) => cache,
            _ => Map::new(),
        };
        let ficha = match cache.get(&binario.clave) {
            Some(Value::Object(f)) if valida(f) && vigente(f)? => f.clone(),
            _ => {
                let mut ficha = self.sondar(binario)?;
                ficha.insert("ts".to_owned(), json!(ahora()));
                let mut guardada = ficha.clone();
                guardada.insert("fecha".to_owned(), json!(fecha_local()));
                let mut archivo = Map::new();
                archivo.insert(binario.clave.clone(), Value::Object(guardada));
                // Sin caché en disco se vuelve a preguntar; la respuesta sigue valiendo.
                let _ = util::guardar_json(Path::new(&ruta), &Value::Object(archivo), None);
                ficha
            }
        };
        let campo = |clave: &str| ficha.get(clave).cloned().unwrap_or(Value::Null);
        if ficha.get("estado") != Some(&json!("verificada")) {
            return Ok(sin(campo("motivo")));
        }
        let datos = match ficha.get("ordenes") {
            Some(Value::Object(ordenes)) => ordenes.get(orden),
            _ => return Err(Corte::Derivar),
        };
        match datos {
            None | Some(Value::Null) => Ok(Capacidad {
                verificada: true,
                version: campo("version"),
                opciones: json!({}),
                motivo: json!("esa orden no existe en el MFLUX instalado"),
            }),
            Some(Value::Object(datos)) => Ok(Capacidad {
                verificada: true,
                version: campo("version"),
                opciones: match datos.get("opciones") {
                    o if !json_py::verdadero(o) => json!({}),
                    o => o.cloned().unwrap_or(Value::Null),
                },
                motivo: Value::Null,
            }),
            Some(_) => Err(Corte::Excepcion("AttributeError")),
        }
    }

    /// `_sondar(binario)`: lo que `mflux-capabilities --format json` declara de cada orden.
    fn sondar(&self, binario: &Binario) -> Paso<Map<String, Value>> {
        let sin = |motivo: String| {
            let mut ficha = Map::new();
            ficha.insert("estado".to_owned(), json!("sin_verificar"));
            ficha.insert("version".to_owned(), Value::Null);
            ficha.insert("ordenes".to_owned(), json!({}));
            ficha.insert("motivo".to_owned(), json!(motivo));
            ficha
        };
        // Sin sitio para la sonda el original nombra el almacenamiento: deriva.
        let entorno = self.entorno().map_err(|_| Corte::Derivar)?;
        if !binario.ejecutable {
            return Ok(sin(
                "no se pudo ejecutar mflux-capabilities (OSError)".to_owned()
            ));
        }
        let plazo = Duration::from_secs(SONDA_TIMEOUT_S);
        let terminado = match (self.lanzar)(&binario.ruta, &entorno, plazo) {
            Ok(Some(t)) => t,
            Ok(None) => {
                return Ok(sin(format!(
                    "mflux-capabilities no respondió en {SONDA_TIMEOUT_S} s"
                )));
            }
            Err(Plazo::Lanzar(causa)) => {
                return Ok(sin(format!(
                    "no se pudo ejecutar mflux-capabilities ({})",
                    clase_os(&causa)
                )));
            }
            Err(_) => return Err(Corte::Derivar),
        };
        // `text=True`: los dos flujos se decodifican antes de mirar el código, y lo que no es
        // UTF-8 sube como `UnicodeDecodeError` sin que el original lo atrape.
        let (Ok(salida), Ok(_)) = (
            String::from_utf8(terminado.stdout),
            std::str::from_utf8(&terminado.stderr),
        ) else {
            return Err(Corte::Excepcion("UnicodeDecodeError"));
        };
        if terminado.codigo != 0 {
            return Ok(sin(format!(
                "mflux-capabilities salió con {}",
                terminado.codigo
            )));
        }
        let salida = salida.replace("\r\n", "\n").replace('\r', "\n");
        let no_se_entiende =
            || sin("mflux-capabilities devolvió algo que no se entiende".to_owned());
        let Some(datos) = json_py::cargar(&salida)? else {
            return Ok(no_se_entiende());
        };
        let Some(ordenes) = leer_ordenes(&datos) else {
            return Ok(no_se_entiende());
        };
        if ordenes.is_empty() {
            return Ok(sin("mflux-capabilities no declaró ninguna orden".to_owned()));
        }
        let mut ficha = Map::new();
        ficha.insert("estado".to_owned(), json!("verificada"));
        ficha.insert(
            "version".to_owned(),
            datos.get("mflux_version").cloned().unwrap_or(Value::Null),
        );
        ficha.insert("ordenes".to_owned(), Value::Object(ordenes));
        ficha.insert("motivo".to_owned(), Value::Null);
        Ok(ficha)
    }

    /// `_entorno_sonda()`: sin credenciales ni red de HF, con HOME, temporales y la caché de
    /// matplotlib en la carpeta de estado de la sonda (solo la última carpeta lleva 0700).
    fn entorno(&self) -> std::io::Result<BTreeMap<String, String>> {
        let base = self.rutas.estado("mflux-sonda");
        let home = self.rutas.home();
        let mut entorno = BTreeMap::from([
            (
                "PATH".to_owned(),
                format!("{home}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"),
            ),
            ("LANG".to_owned(), "es_ES.UTF-8".to_owned()),
            ("HF_HUB_OFFLINE".to_owned(), "1".to_owned()),
            ("HF_HUB_DISABLE_TELEMETRY".to_owned(), "1".to_owned()),
            ("PYTHONDONTWRITEBYTECODE".to_owned(), "1".to_owned()),
        ]);
        for (clave, sub) in [
            ("HOME", "home"),
            ("TMPDIR", "tmp"),
            ("MPLCONFIGDIR", "matplotlib"),
        ] {
            let ruta = format!("{base}/{sub}");
            util::makedirs(&ruta, 0o700)?;
            entorno.insert(clave.to_owned(), ruta);
        }
        Ok(entorno)
    }
}

impl Binario {
    fn de(rutas: &RutasBrida, registro: &Map<String, Value>, ruta: String) -> Result<Self, Corte> {
        let meta = std::fs::metadata(&ruta).map_err(|_| Corte::Derivar)?;
        let mtime = st_mtime(&meta);
        if mtime < 0.0 {
            return Err(Corte::Derivar);
        }
        let version = deteccion::version_instalada(rutas, registro, "mflux")
            .map_err(|_| Corte::Derivar)?
            .unwrap_or_default();
        let clave = format!(
            "{}|{}|{}|{version}",
            util::realpath(&ruta),
            meta.size(),
            mtime.trunc()
        );
        let mut cabecera = Vec::with_capacity(4);
        std::fs::File::open(&ruta)
            .and_then(|f| f.take(4).read_to_end(&mut cabecera))
            .map_err(|_| Corte::Derivar)?;
        Ok(Self {
            ruta,
            clave,
            ejecutable: ejecutable_por_el_sistema(&cabecera),
        })
    }
}

/// `st_mtime` como lo arma `CPython` (`seg + nseg * 1e-9` en un `double`): con los nanosegundos
/// muy cerca del segundo siguiente, `int()` ya da ese segundo.
#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "es la misma conversión a double que hace CPython"
)]
fn st_mtime(meta: &std::fs::Metadata) -> f64 {
    meta.mtime() as f64 + meta.mtime_nsec() as f64 * 1e-9
}

/// `execve` de macOS: un guion con `#!` o un Mach-O (delgado o universal, en cualquier orden de
/// bytes). `posix_spawnp`, que usa Rust, reintentaría lo demás con `/bin/sh`; `Popen` no.
fn ejecutable_por_el_sistema(cabecera: &[u8]) -> bool {
    const MAGIAS: [[u8; 4]; 6] = [
        [0xcf, 0xfa, 0xed, 0xfe],
        [0xce, 0xfa, 0xed, 0xfe],
        [0xfe, 0xed, 0xfa, 0xcf],
        [0xfe, 0xed, 0xfa, 0xce],
        [0xca, 0xfe, 0xba, 0xbe],
        [0xbe, 0xba, 0xfe, 0xca],
    ];
    cabecera.starts_with(b"#!") || MAGIAS.iter().any(|m| cabecera == m)
}

/// `type(e).__name__` del `OSError` que levanta `Popen` al no poder lanzar.
fn clase_os(causa: &std::io::Error) -> &'static str {
    match causa.raw_os_error() {
        Some(libc::ENOENT) => "FileNotFoundError",
        Some(libc::EACCES | libc::EPERM) => "PermissionError",
        Some(libc::ENOTDIR) => "NotADirectoryError",
        Some(libc::EISDIR) => "IsADirectoryError",
        Some(libc::EAGAIN) => "BlockingIOError",
        Some(libc::EINTR) => "InterruptedError",
        _ => "OSError",
    }
}

/// Las órdenes de la respuesta, como las arma el original; `None` si lanzaría (`KeyError`,
/// `TypeError`): «no se entiende».
fn leer_ordenes(datos: &Value) -> Option<Map<String, Value>> {
    let Value::Object(datos) = datos else {
        return None;
    };
    let mut ordenes = Map::new();
    for c in iterable(datos.get("commands")?)? {
        let Value::Object(c) = c else {
            continue;
        };
        if !json_py::verdadero(c.get("command")) {
            continue;
        }
        let opciones_crudas = match c.get("options") {
            o if !json_py::verdadero(o) => &[][..],
            Some(o) => iterable(o)?,
            None => &[][..],
        };
        let mut opciones = Map::new();
        for o in opciones_crudas {
            let Value::Object(o) = o else {
                continue;
            };
            if !json_py::verdadero(o.get("flag")) {
                continue;
            }
            let estado = py::texto_de(Some(o.get("status")?));
            opciones.insert(py::texto_de(o.get("flag")), Value::String(estado));
        }
        let campo = |clave: &str| c.get(clave).cloned().unwrap_or(Value::Null);
        ordenes.insert(
            py::texto_de(c.get("command")),
            json!({"modulo": campo("module"), "cobertura": campo("coverage"),
                   "opciones": opciones}),
        );
    }
    Some(ordenes)
}

/// `for x in valor`: los elementos de una lista; un objeto o un texto dan claves o letras, que
/// nunca son objetos y no cuentan; lo demás no se puede recorrer.
fn iterable(valor: &Value) -> Option<&[Value]> {
    match valor {
        Value::Array(lista) => Some(lista),
        Value::Object(_) | Value::String(_) => Some(&[]),
        _ => None,
    }
}

/// `_ficha_valida(ficha)`.
fn valida(ficha: &Map<String, Value>) -> bool {
    matches!(ficha.get("estado"), Some(Value::String(e)) if e == "verificada" || e == "sin_verificar")
        && matches!(ficha.get("ordenes"), Some(Value::Object(_)))
}

/// `_ficha_vigente(ficha)`: una verificada vale siempre; un fallo, cinco minutos desde `ts`.
/// `float()` de un texto (que admite `inf`, `1_0`, espacios…) deriva.
fn vigente(ficha: &Map<String, Value>) -> Paso<bool> {
    if ficha.get("estado") == Some(&json!("verificada")) {
        return Ok(true);
    }
    let ts = match ficha.get("ts") {
        v if !json_py::verdadero(v) => 0.0,
        Some(Value::Bool(true)) => 1.0,
        Some(Value::Number(n)) => match n.as_f64() {
            Some(f) if f.is_finite() => f,
            _ => return Err(Corte::Derivar),
        },
        Some(Value::String(_)) => return Err(Corte::Derivar),
        // `float()` de una lista o un objeto: `TypeError`, que no vale.
        _ => return Ok(false),
    };
    Ok(util::reciente(ts, CAPACIDADES_FALLO_TTL_S, ahora()))
}

/// `"; ".join(dict.fromkeys(motivos))`: sin repetir, en su orden. Un motivo que no es texto
/// lanza `TypeError` (no se puede usar como clave o no se puede unir).
fn unir_motivos(motivos: &[Value]) -> Paso<String> {
    let mut vistos = BTreeSet::new();
    let mut unidos = Vec::new();
    for m in motivos {
        let Value::String(m) = m else {
            return Err(Corte::Excepcion("TypeError"));
        };
        if vistos.insert(m.as_str()) {
            unidos.push(m.as_str());
        }
    }
    Ok(unidos.join("; "))
}

/// `motor_mflux.ORDEN_MFLUX.fullmatch(orden)`: `mflux-generate[a-z0-9-]*`.
fn orden_valida(orden: &str) -> bool {
    orden.strip_prefix(ORDEN_POR_DEFECTO).is_some_and(|resto| {
        resto
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    })
}

/// `time.time()`.
fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// `time.strftime("%F %T")`, en la hora local.
fn fecha_local() -> String {
    jiff::ZonedDateTime::now()
        .strftime("%Y-%m-%d %H:%M:%S")
        .to_string()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_orden_de_mflux_como_su_patron() {
        assert!(orden_valida("mflux-generate"));
        assert!(orden_valida("mflux-generate-kontext"));
        assert!(!orden_valida("mflux-generate "));
        assert!(!orden_valida("mflux-generatE"));
        assert!(!orden_valida("otra"));
    }

    #[test]
    fn la_pila_sin_mflux_solo_cuenta_las_plantillas_con_lora() {
        let plantilla = |motor: &str, loras: Value, binario: Value| {
            let Value::Object(p) = json!({"id": "p", "version": 1, "motor": motor,
                                          "admite_loras": loras, "binario": binario})
            else {
                unreachable!()
            };
            p
        };
        let carpeta = tempfile_dir();
        let rutas = rutas_de_prueba(&carpeta);
        let sonda = Sonda {
            rutas: &rutas,
            binario: None,
            lanzar: falla_lanzar,
        };
        let (aplica, pila) = sonda
            .pila_lora(&[
                plantilla("mflux", json!(false), Value::Null),
                plantilla("comfyui", json!(true), Value::Null),
            ])
            .unwrap();
        assert!(!aplica);
        assert_eq!(pila.get("estado"), Some(&json!("sin_plantillas")));
        let (aplica, pila) = sonda
            .pila_lora(&[
                plantilla("mflux", json!(1), json!("")),
                plantilla("mflux", json!(true), json!("mflux-generate-b")),
            ])
            .unwrap();
        assert!(aplica, "sin comprobar, se da por buena");
        assert_eq!(
            pila.get("ordenes"),
            Some(&json!({
                "mflux-generate": {"estado": "sin_verificar", "honra": null, "plantillas": ["p@v1"],
                                   "motivo": SIN_BINARIO},
                "mflux-generate-b": {"estado": "sin_verificar", "honra": null,
                                     "plantillas": ["p@v1"], "motivo": SIN_BINARIO},
            }))
        );
        assert_eq!(pila.get("motivo"), Some(&json!(SIN_BINARIO)), "sin repetir");
        assert_eq!(
            sonda
                .pila_lora(&[plantilla("mflux", json!(1), json!("otra"))])
                .err(),
            Some(Corte::Derivar),
            "una orden que no es de MFLUX"
        );
        let _ = std::fs::remove_dir_all(&carpeta);
    }

    #[test]
    fn el_sistema_solo_ejecuta_guiones_y_mach_o() {
        assert!(ejecutable_por_el_sistema(b"#!/bin/sh"));
        assert!(ejecutable_por_el_sistema(&[0xcf, 0xfa, 0xed, 0xfe]));
        assert!(ejecutable_por_el_sistema(&[0xca, 0xfe, 0xba, 0xbe]));
        assert!(!ejecutable_por_el_sistema(b"echo"));
        assert!(!ejecutable_por_el_sistema(b"#"));
        assert!(!ejecutable_por_el_sistema(b""));
    }

    #[test]
    fn la_clase_del_error_de_lanzar_como_popen() {
        let de = |n| clase_os(&std::io::Error::from_raw_os_error(n));
        assert_eq!(de(libc::ENOENT), "FileNotFoundError");
        assert_eq!(de(libc::EACCES), "PermissionError");
        assert_eq!(de(libc::EPERM), "PermissionError");
        assert_eq!(de(libc::ENOEXEC), "OSError");
        assert_eq!(de(libc::E2BIG), "OSError");
    }

    #[test]
    fn las_ordenes_de_la_respuesta_como_las_arma_el_original() {
        let datos = json!({"mflux_version": "0.9", "commands": [
            {"command": "mflux-generate", "module": "m", "coverage": 1,
             "options": [{"flag": "--lora", "status": "honored"}, {"flag": "", "status": "x"},
                         "--suelta", {"flag": 7, "status": null}]},
            {"command": ""}, 5, {"command": ["a", 1], "options": {"--x": 1}},
            {"command": "mflux-generate", "options": "abc"},
        ]});
        let ordenes = leer_ordenes(&datos).unwrap();
        assert_eq!(
            Value::Object(ordenes),
            json!({
                "mflux-generate": {"modulo": null, "cobertura": null, "opciones": {}},
                "['a', 1]": {"modulo": null, "cobertura": null, "opciones": {}},
            }),
            "la repetida se queda en su sitio con el último valor"
        );
        let opciones = leer_ordenes(&json!({"commands": [{"command": "a",
            "options": [{"flag": "--lora", "status": "honored"}, {"flag": 7, "status": null}]}]}))
        .unwrap();
        assert_eq!(
            opciones["a"]["opciones"],
            json!({"--lora": "honored", "7": "None"})
        );
        assert_eq!(leer_ordenes(&json!([])), None, "una lista no tiene claves");
        assert_eq!(leer_ordenes(&json!({})), None, "KeyError");
        assert_eq!(leer_ordenes(&json!({"commands": 1})), None, "TypeError");
        assert_eq!(
            leer_ordenes(&json!({"commands": [{"command": "a", "options": 3}]})),
            None
        );
        assert_eq!(
            leer_ordenes(&json!({"commands": [{"command": "a", "options": [{"flag": "x"}]}]})),
            None,
            "KeyError de status"
        );
        assert_eq!(
            leer_ordenes(&json!({"commands": {"a": {}}})).map(|o| o.len()),
            Some(0)
        );
    }

    #[test]
    fn la_vigencia_de_un_fallo_guardado() {
        let ficha = |ts: Value| {
            json!({"estado": "sin_verificar", "ordenes": {}, "ts": ts})
                .as_object()
                .cloned()
                .unwrap()
        };
        assert_eq!(vigente(&ficha(json!(ahora()))), Ok(true));
        assert_eq!(vigente(&ficha(json!(1.0e300))), Ok(false));
        assert_eq!(vigente(&ficha(json!(ahora() - 400.0))), Ok(false));
        assert_eq!(vigente(&ficha(json!(0))), Ok(false));
        assert_eq!(vigente(&ficha(json!(true))), Ok(false));
        assert_eq!(vigente(&ficha(json!([1]))), Ok(false));
        assert_eq!(vigente(&ficha(json!("1"))), Err(Corte::Derivar));
        let verificada = json!({"estado": "verificada", "ordenes": {}, "ts": "x"});
        assert_eq!(vigente(verificada.as_object().unwrap()), Ok(true));
    }

    #[test]
    fn los_motivos_se_unen_sin_repetir_y_solo_si_son_texto() {
        assert_eq!(
            unir_motivos(&[json!("a"), json!("b"), json!("a")]),
            Ok("a; b".to_owned())
        );
        assert_eq!(
            unir_motivos(&[json!("a"), json!(1)]),
            Err(Corte::Excepcion("TypeError"))
        );
    }

    fn falla_lanzar(
        _: &str,
        _: &BTreeMap<String, String>,
        _: Duration,
    ) -> Result<Option<Terminado>, Plazo> {
        Err(Plazo::Lanzar(std::io::Error::from_raw_os_error(
            libc::EACCES,
        )))
    }

    #[expect(clippy::unnecessary_wraps, reason = "tiene la firma de un lanzador")]
    fn agota(
        _: &str,
        _: &BTreeMap<String, String>,
        _: Duration,
    ) -> Result<Option<Terminado>, Plazo> {
        Ok(None)
    }

    #[expect(clippy::unnecessary_wraps, reason = "tiene la firma de un lanzador")]
    fn muere(
        _: &str,
        _: &BTreeMap<String, String>,
        _: Duration,
    ) -> Result<Option<Terminado>, Plazo> {
        Ok(Some(Terminado {
            codigo: -9,
            stdout: Vec::new(),
            stderr: Vec::new(),
        }))
    }

    #[expect(clippy::unnecessary_wraps, reason = "tiene la firma de un lanzador")]
    fn latin1(
        _: &str,
        _: &BTreeMap<String, String>,
        _: Duration,
    ) -> Result<Option<Terminado>, Plazo> {
        Ok(Some(Terminado {
            codigo: 3,
            stdout: Vec::new(),
            stderr: vec![0xe9],
        }))
    }

    #[test]
    fn la_sonda_con_un_lanzador_que_falla() {
        let carpeta = tempfile_dir();
        let rutas = rutas_de_prueba(&carpeta);
        let binario = Binario {
            ruta: "/x/mflux-capabilities".to_owned(),
            clave: "k".to_owned(),
            ejecutable: true,
        };
        let motivo = |lanzar: Lanzador| {
            let sonda = Sonda {
                rutas: &rutas,
                binario: None,
                lanzar,
            };
            sonda.sondar(&binario).map(|f| f["motivo"].clone())
        };
        assert_eq!(
            motivo(falla_lanzar),
            Ok(json!(
                "no se pudo ejecutar mflux-capabilities (PermissionError)"
            ))
        );
        assert_eq!(
            motivo(agota),
            Ok(json!("mflux-capabilities no respondió en 120 s"))
        );
        assert_eq!(motivo(muere), Ok(json!("mflux-capabilities salió con -9")));
        assert_eq!(
            motivo(latin1),
            Err(Corte::Excepcion("UnicodeDecodeError")),
            "se decodifica antes de mirar el código"
        );
        let _ = std::fs::remove_dir_all(&carpeta);
    }

    fn rutas_de_prueba(tmp: &str) -> RutasBrida {
        let prueba = format!("{tmp}/btmp/pruebas-gestor/p");
        // INFALLIBLE: carpetas dentro del temporal de la prueba.
        std::fs::create_dir_all(format!("{prueba}/datos")).expect("crear prueba");
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(format!("{tmp}/home")).expect("crear home");
        let vars = BTreeMap::from([
            ("HOME".to_owned(), format!("{tmp}/home")),
            ("BRIDA_TMP".to_owned(), format!("{tmp}/btmp")),
            ("GESTOR_PRUEBA".to_owned(), prueba.clone()),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos")),
        ]);
        // INFALLIBLE: un entorno de prueba completo siempre resuelve.
        RutasBrida::resolver(&brida_nucleo::Entorno::nuevo(vars, format!("{tmp}/home")))
            .expect("resolver rutas")
    }

    fn tempfile_dir() -> String {
        let carpeta = std::env::temp_dir().join(format!(
            "brida-mflux-{}-{}",
            std::process::id(),
            ahora().to_bits()
        ));
        std::fs::create_dir_all(&carpeta).unwrap();
        carpeta.to_string_lossy().into_owned()
    }
}
