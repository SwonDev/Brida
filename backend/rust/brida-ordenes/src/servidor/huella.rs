//! La huella de memoria del backend, con la que la guardia prevé después lo que pedirá cada modelo a
//! cada contexto (`memoria-modelos.json`, que lee [`brida_nucleo::memoria`]).
//!
//! Tras cargar un modelo se anota un punto (`anotar`, origen «carga») y, tras cada generación, como
//! mucho cada 30 s por modelo, se observa la huella (`observar`): lo que supere a la de la carga a
//! ese contexto es el pico de generación. Las dos van en un hilo aparte y un fallo solo deja una
//! línea en el registro de la instancia: nunca corta una respuesta.
//!
//! La huella es la memoria física del proceso (`ri_phys_footprint` de `proc_pid_rusage`, que cuenta
//! los búferes de Metal), en GiB con un decimal, más los pesos que llama.cpp mapea sin que la huella
//! los cuente. La de un motor que reparte su memoria en su árbol de procesos es la suma del árbol
//! ([`memoria_sistema::huella_motor_gib`]).
//!
//! Un `memoria-modelos.json` o un catálogo que solo Python lee (`NaN`, enteros enormes…) también
//! deriva antes de servir. Si aparece después, entre la comprobación y la medida, la medida se salta
//! en silencio, mientras que el original lo habría reescrito. Tampoco se calcula el modelo que
//! `anotar` devuelve, porque nadie lo usa.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use brida_nucleo::{
    Cerrojo, RutasBrida, convivencia, json_py, libproc, memoria, memoria_sistema, util,
};
use serde_json::{Map, Value, json};

use super::gestor::{Fallo, Gestor};
use super::liberar::Registro;
use super::proxy;

/// `MOTORES_SIN_CALIBRAR`: su huella aún no se anota.
const MOTORES_SIN_CALIBRAR: [&str; 2] = ["magnitude", "ollama"];

/// `MAX_PUNTOS`: los puntos que se guardan por modelo y motor (los más recientes).
const MAX_PUNTOS: usize = 40;

/// Lo que separa dos observaciones del mismo modelo (`_ULTIMA_HUELLA`).
const ESPACIADO: Duration = Duration::from_secs(30);

/// Cuándo se mide: tras cargar (un punto, siempre) o tras generar (el pico, espaciado).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Momento {
    Carga,
    Generacion,
}

/// `_ULTIMA_HUELLA`: cuándo se midió por última vez cada modelo.
#[derive(Default)]
pub(super) struct Espaciado(Mutex<HashMap<String, Instant>>);

impl Espaciado {
    /// Si toca medir `ident` ahora, y si toca, lo anota. Tras cargar siempre toca.
    fn turno(&self, ident: &str, momento: Momento) -> bool {
        let mut ultimas = self
            .0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let ahora = Instant::now();
        let reciente = ultimas
            .get(ident)
            .is_some_and(|ultima| ahora.duration_since(*ultima) < ESPACIADO);
        if momento == Momento::Generacion && reciente {
            return false;
        }
        ultimas.insert(ident.to_owned(), ahora);
        true
    }
}

/// `spec.get("motor_elegido") or motor`: el motor con el que `capacidad` anota.
pub(super) fn motor_de<'a>(
    elegido: Option<&'a Value>,
    motor: Option<&'a Value>,
) -> Option<&'a Value> {
    if json_py::verdadero(elegido) {
        elegido
    } else {
        motor
    }
}

/// Lo que `capacidad` mediría de un modelo con este `contexto` y este `motor`, comprobado antes de
/// servir. Derivan un motor que no es un texto, un contexto que no es un entero y un
/// `memoria-modelos.json` o un catálogo que solo Python lee. Sin contexto o sin motor, `capacidad`
/// no mide nada.
pub(super) fn comprobar(
    rutas: &RutasBrida,
    (contexto, motor): (Option<&Value>, Option<&Value>),
) -> Result<(), Fallo> {
    if !mide(contexto, motor)? {
        return Ok(());
    }
    let memoria = PathBuf::from(rutas.estado(memoria::ARCHIVO));
    if leer_como_python(&memoria).is_none()
        || leer_como_python(Path::new(rutas.catalogo())).is_none()
    {
        return Err(Fallo::NoPortado("un JSON de capacidad que solo Python lee"));
    }
    Ok(())
}

/// Si `capacidad` mide con este `contexto` y este `motor`: los dos verdaderos, un motor de
/// texto y un contexto entero. Lo demás deriva.
fn mide(contexto: Option<&Value>, motor: Option<&Value>) -> Result<bool, Fallo> {
    if !json_py::verdadero(contexto) || !json_py::verdadero(motor) {
        return Ok(false);
    }
    match motor {
        Some(Value::String(_)) if matches!(contexto, Some(Value::Number(n)) if n.is_i64()) => {
            Ok(true)
        }
        Some(Value::String(_)) => Err(Fallo::NoPortado("un contexto que no es un entero")),
        _ => Err(Fallo::NoPortado("un motor que no es un texto")),
    }
}

/// De qué proceso se mide la huella.
#[derive(Clone, Copy)]
pub(super) enum Origen {
    /// `_anotar_huella(ident, pid, …)`: el backend que arrancó el gestor (sin PID, nada).
    Pid(Option<u32>),
    /// `_anotar_huella_puerto(ident, puerto, …)`: un servidor dedicado, que es otro proceso; se mide el
    /// que escucha en su puerto (`lsof`, ya en el hilo de la medida).
    Puerto(u16),
}

/// `_anotar_huella` y `_anotar_huella_puerto` (`carga=…`): mide la huella del backend en un hilo aparte
/// si hay PID (o puerto), contexto y motor, y si toca. Lo que [`comprobar`] no admite no se mide, ni
/// un modelo cargado con más de lo que dice el catálogo: no sería la medida de su configuración.
pub(super) fn anotar(
    gestor: &Gestor,
    (ident, origen): (&str, Origen),
    (contexto, motor): (Option<&Value>, Option<&Value>),
    momento: Momento,
) {
    let origen = match origen {
        Origen::Pid(Some(pid)) if pid != 0 => Origen::Pid(Some(pid)),
        Origen::Puerto(puerto) if puerto != 0 => Origen::Puerto(puerto),
        Origen::Pid(_) | Origen::Puerto(_) => return,
    };
    let (Some(Value::Number(contexto)), Some(Value::String(motor))) = (contexto, motor) else {
        return;
    };
    let Some(contexto) = contexto.as_i64().filter(|c| *c != 0) else {
        return;
    };
    if motor.is_empty()
        || convivencia::pide_de_mas(gestor.rutas(), ident)
        || !gestor.huellas().turno(ident, momento)
    {
        return;
    }
    let medida = Medida {
        clave: Clave {
            ident: ident.to_owned(),
            motor: motor.clone(),
            contexto,
        },
        origen,
        momento,
        rutas: gestor.rutas().clone(),
        instancia: gestor.instancia().to_owned(),
        registro: gestor.registro().archivo,
    };
    std::thread::spawn(move || medida.medir());
}

/// Lo que el hilo de la medida necesita, sin el gestor.
struct Medida {
    clave: Clave,
    origen: Origen,
    momento: Momento,
    rutas: RutasBrida,
    instancia: String,
    registro: PathBuf,
}

impl Medida {
    /// `medir()`: la huella, más los pesos que no cuenta, en un punto o en una observación. Lo que
    /// lanzaría en el original queda en el registro con el nombre de la excepción.
    fn medir(self) {
        let pid = match self.origen {
            Origen::Pid(pid) => pid,
            // Si no se sabe quién escucha, esta vez no se anota nada.
            Origen::Puerto(puerto) => libproc::oyentes(puerto)
                .ok()
                .and_then(|pids| u32::try_from(*pids.first()?).ok()),
        };
        let Some(pid) = pid else {
            return;
        };
        let huella =
            memoria_sistema::huella_motor_gib(i64::from(pid), Some(self.clave.motor.as_str()));
        let huella = match huella {
            Ok(Some(huella)) if huella != 0.0 => huella,
            Ok(_) => return,
            Err(_) => return self.fallo("OSError"),
        };
        let resultado =
            pesos_fuera_de_la_huella(&self.rutas, &self.clave.ident).and_then(|pesos| {
                let Some(pesos) = pesos else {
                    return Ok(());
                };
                let ruta = PathBuf::from(self.rutas.estado(memoria::ARCHIVO));
                match self.momento {
                    Momento::Carga => self.clave.anotar(&ruta, huella + pesos),
                    Momento::Generacion => self.clave.observar(&ruta, huella + pesos),
                }
            });
        if let Err(excepcion) = resultado {
            self.fallo(excepcion);
        }
    }

    /// Lo que lanzaría en el original: una línea en el registro con el nombre de la excepción.
    fn fallo(self, excepcion: &str) {
        let registro = Registro {
            instancia: &self.instancia,
            archivo: self.registro,
            rutas: &self.rutas,
        };
        registro.log(&format!(
            "memoria: no pude anotar la memoria de {} ({excepcion})",
            self.clave.ident
        ));
    }
}

/// El registro de un modelo y un motor en `memoria-modelos.json`, y el contexto al que se mide.
struct Clave {
    ident: String,
    motor: String,
    contexto: i64,
}

impl Clave {
    /// `memoria.anotar(…, origen="carga")`: un punto más, como mucho `MAX_PUNTOS`.
    fn anotar(&self, ruta: &Path, huella: f64) -> Result<(), &'static str> {
        if MOTORES_SIN_CALIBRAR.contains(&self.motor.as_str()) {
            return Ok(());
        }
        self.reescribir(ruta, |registro| {
            let mut puntos = match registro.get("puntos") {
                None => Vec::new(),
                Some(valor) if !json_py::verdadero(Some(valor)) => Vec::new(),
                Some(Value::Array(puntos)) => {
                    puntos[puntos.len().saturating_sub(MAX_PUNTOS - 1)..].to_vec()
                }
                // `{…}[-39:]`: los slices se pueden hashear y no son una clave.
                Some(Value::Object(_)) => return Err("KeyError"),
                Some(_) => return Err("TypeError"),
            };
            puntos.push(self.punto(huella, "carga"));
            registro.insert("puntos".into(), Value::Array(puntos));
            Ok(true)
        })
    }

    /// `memoria.observar(…)`: sin carga a este contexto, el punto pasa a serlo; con ella, lo que la
    /// supere en más de 0,1 GiB sobre el pico anotado es el pico nuevo. Si no hay nada nuevo, el
    /// archivo no se reescribe.
    fn observar(&self, ruta: &Path, huella: f64) -> Result<(), &'static str> {
        if MOTORES_SIN_CALIBRAR.contains(&self.motor.as_str()) {
            return Ok(());
        }
        self.reescribir(ruta, |registro| {
            let puntos = registro
                .entry("puntos")
                .or_insert_with(|| Value::Array(Vec::new()));
            let puntos = match puntos {
                Value::Array(puntos) => puntos,
                Value::Null | Value::Bool(_) | Value::Number(_) => return Err("TypeError"),
                Value::String(_) | Value::Object(_) => return Err("AttributeError"),
            };
            let mut mismo = None;
            for (i, punto) in puntos.iter().enumerate() {
                let Value::Object(punto) = punto else {
                    return Err("AttributeError");
                };
                if igual_a_entero(punto.get("contexto"), self.contexto)
                    && numero(punto.get("huella_gib")).is_some()
                {
                    mismo = Some(i);
                }
            }
            let ultimo = mismo.and_then(|i| puntos.get_mut(i)?.as_object_mut());
            match ultimo {
                None => puntos.push(self.punto(huella, "observado")),
                Some(ultimo) => {
                    let anterior = numero(ultimo.get("huella_gib")).unwrap_or_default();
                    let exceso = huella - anterior;
                    let pico = numero(ultimo.get("pico_gib")).unwrap_or_default();
                    if exceso <= pico + 0.1 {
                        return Ok(false);
                    }
                    let pico = json_py::redondear(exceso.max(0.0), 3);
                    ultimo.insert("pico_gib".into(), json!(pico));
                    ultimo.insert("pico_fecha".into(), json!(fecha()));
                }
            }
            let sobra = puntos.len().saturating_sub(MAX_PUNTOS);
            puntos.drain(..sobra);
            Ok(true)
        })
    }

    /// `{"contexto", "huella_gib", "pico_gib": None, "origen", "fecha", "version_motor": None}`.
    fn punto(&self, huella: f64, origen: &str) -> Value {
        json!({
            "contexto": self.contexto,
            "huella_gib": json_py::redondear(huella, 3),
            "pico_gib": null,
            "origen": origen,
            "fecha": fecha(),
            "version_motor": null,
        })
    }

    /// Bajo el cerrojo `<ruta>.lock`: lee el archivo (lo que no es un objeto vale `{}`), toma el
    /// registro del modelo y el motor (`setdefault`) y, si `cambio` dice que cambió, lo marca como
    /// actualizado y lo guarda.
    fn reescribir(
        &self,
        ruta: &Path,
        cambio: impl FnOnce(&mut Map<String, Value>) -> Result<bool, &'static str>,
    ) -> Result<(), &'static str> {
        let mut cerrojo = ruta.as_os_str().to_owned();
        cerrojo.push(".lock");
        // `util.cerrojo` envuelve en `ErrorAperturaCerrojo` lo que falla al abrir; un `flock` que el
        // volumen no admite es un `OSError`.
        let _cerrojo = Cerrojo::tomar(Path::new(&cerrojo)).map_err(|error| match error {
            brida_nucleo::Error::Io { .. } => "ErrorAperturaCerrojo",
            _ => "OSError",
        })?;
        let Some(leido) = leer_como_python(ruta) else {
            return Ok(());
        };
        let mut datos = match leido {
            Value::Object(datos) => datos,
            _ => Map::new(),
        };
        let del_modelo = datos
            .entry(self.ident.clone())
            .or_insert_with(|| Value::Object(Map::new()));
        let Value::Object(del_modelo) = del_modelo else {
            return Err("AttributeError");
        };
        let registro = del_modelo
            .entry(self.motor.clone())
            .or_insert_with(|| json!({"puntos": []}));
        let Value::Object(registro) = registro else {
            return Err("AttributeError");
        };
        if !cambio(registro)? {
            return Ok(());
        }
        registro.insert("actualizado".into(), json!(fecha()));
        util::guardar_json(ruta, &Value::Object(datos), Some(0o600))
            .map_err(|error| clase_os(&error))
    }
}

/// `util.leer_json(ruta, {}) or {}`: `{}` si no se puede leer o no es JSON. `None` si es un JSON
/// que solo Python lee o que no se volvería a escribir igual: esa medida no se anota.
fn leer_como_python(ruta: &Path) -> Option<Value> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Some(Value::Object(Map::new()));
    };
    match proxy::json_de_texto(&bytes) {
        Ok(Some(valor)) if json_py::fiel(&valor) => Some(valor),
        Ok(Some(_)) | Err(_) => None,
        Ok(None) => Some(Value::Object(Map::new())),
    }
}

/// `memoria.pesos_fuera_de_la_huella(spec)`, con la spec del catálogo (`memoria.catalogo()`). `Ok(None)`
/// si el catálogo solo lo lee Python.
fn pesos_fuera_de_la_huella(rutas: &RutasBrida, ident: &str) -> Result<Option<f64>, &'static str> {
    let Some(catalogo) = leer_como_python(Path::new(rutas.catalogo())) else {
        return Ok(None);
    };
    pesos_del_catalogo(&catalogo, ident).map(Some)
}

/// Los GiB de pesos de `ident` que llama.cpp mapea sin que la huella los cuente: sus `pesos_gib` si
/// su motor es `llamacpp` y no lleva `--no-mmap`. `Err` con la excepción que lanzaría el original.
fn pesos_del_catalogo(catalogo: &Value, ident: &str) -> Result<f64, &'static str> {
    let Value::Object(catalogo) = catalogo else {
        return Ok(0.0);
    };
    let modelos = match catalogo.get("modelos") {
        None => catalogo,
        Some(Value::Object(modelos)) => modelos,
        Some(_) => return Err("AttributeError"),
    };
    let Some(Value::Object(spec)) = modelos.get(ident) else {
        return Ok(0.0);
    };
    if spec.get("motor").and_then(Value::as_str) != Some("llamacpp") {
        return Ok(0.0);
    }
    let sin_mmap = match spec.get("extra_args") {
        None => false,
        Some(valor) if !json_py::verdadero(Some(valor)) => false,
        Some(Value::Array(extra)) => extra.iter().any(|a| a.as_str() == Some("--no-mmap")),
        Some(Value::String(extra)) => extra.contains("--no-mmap"),
        Some(Value::Object(extra)) => extra.contains_key("--no-mmap"),
        Some(_) => return Err("TypeError"),
    };
    if sin_mmap {
        return Ok(0.0);
    }
    Ok(numero(spec.get("pesos_gib")).unwrap_or_default())
}

/// El nombre de la clase de `OSError` que Python daría a un error de E/S.
fn clase_os(error: &brida_nucleo::Error) -> &'static str {
    match error {
        brida_nucleo::Error::Io { causa, .. } => super::proxy::clase_io(causa),
        _ => "OSError",
    }
}

/// `_f(v)`: el número de un entero o un flotante de JSON (no de un booleano).
fn numero(valor: Option<&Value>) -> Option<f64> {
    match valor {
        Some(Value::Number(n)) => n.as_i64().and_then(memoria::exacto).or_else(|| n.as_f64()),
        _ => None,
    }
}

/// `valor == contexto` en Python: un entero, un flotante o un booleano con el mismo valor.
fn igual_a_entero(valor: Option<&Value>, contexto: i64) -> bool {
    match valor {
        Some(Value::Bool(b)) => i64::from(*b) == contexto,
        Some(Value::Number(n)) => n.as_i64().map_or_else(
            || {
                n.as_f64()
                    .is_some_and(|f| Some(f) == memoria::exacto(contexto))
            },
            |entero| entero == contexto,
        ),
        _ => false,
    }
}

/// `time.strftime("%F %T")`, en la hora local.
fn fecha() -> String {
    jiff::ZonedDateTime::now().strftime("%F %T").to_string()
}

/// `procesos._rusage(pid)`: el `rusage_info_v4` del proceso, o `None` si no se puede leer.
pub(super) fn rusage(pid: u32) -> Option<libc::rusage_info_v4> {
    let pid = libc::c_int::try_from(pid).ok()?;
    let mut info = std::mem::MaybeUninit::<libc::rusage_info_v4>::zeroed();
    // SAFETY: `info` es un `rusage_info_v4`, el tamaño que pide la versión 4, y vive mientras dura
    // la llamada, que solo escribe en él.
    let codigo = unsafe {
        libc::proc_pid_rusage(
            pid,
            libc::RUSAGE_INFO_V4,
            info.as_mut_ptr().cast::<libc::rusage_info_t>(),
        )
    };
    // SAFETY: estaba a ceros y `proc_pid_rusage` devolvió 0, así que la rellenó entera.
    (codigo == 0).then(|| unsafe { info.assume_init() })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// Una carpeta propia de esta prueba, vacía.
    fn carpeta(nombre: &str) -> PathBuf {
        let carpeta =
            std::env::temp_dir().join(format!("brida-huella-{nombre}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&carpeta);
        std::fs::create_dir_all(&carpeta).unwrap();
        carpeta
    }

    fn clave() -> Clave {
        Clave {
            ident: "m".into(),
            motor: "llamacpp".into(),
            contexto: 4096,
        }
    }

    fn puntos(ruta: &Path) -> Vec<Value> {
        let datos: Value = serde_json::from_str(&std::fs::read_to_string(ruta).unwrap()).unwrap();
        datos["m"]["llamacpp"]["puntos"].as_array().unwrap().clone()
    }

    #[test]
    fn la_carga_anota_un_punto_y_la_generacion_solo_un_pico_nuevo() {
        let carpeta = carpeta("pico");
        let ruta = carpeta.join("memoria-modelos.json");
        clave().anotar(&ruta, 2.0).unwrap();
        let punto = &puntos(&ruta)[0];
        assert_eq!(punto["huella_gib"], json!(2.0));
        assert_eq!(punto["origen"], json!("carga"));
        assert_eq!(punto["pico_gib"], Value::Null);
        // 0,05 GiB más no es un pico: el archivo no cambia.
        let antes = std::fs::read(&ruta).unwrap();
        clave().observar(&ruta, 2.05).unwrap();
        assert_eq!(std::fs::read(&ruta).unwrap(), antes);
        clave().observar(&ruta, 2.5).unwrap();
        let lista = puntos(&ruta);
        assert_eq!(lista.len(), 1);
        assert_eq!(lista[0]["pico_gib"], json!(0.5));
        assert!(lista[0].get("pico_fecha").is_some());
        let _ = std::fs::remove_dir_all(carpeta);
    }

    #[test]
    fn sin_carga_a_ese_contexto_la_observacion_es_el_punto() {
        let carpeta = carpeta("observado");
        let ruta = carpeta.join("memoria-modelos.json");
        std::fs::write(
            &ruta,
            r#"{"m": {"llamacpp": {"puntos": [{"contexto": 8192, "huella_gib": 3}]}}}"#,
        )
        .unwrap();
        clave().observar(&ruta, 2.25).unwrap();
        let lista = puntos(&ruta);
        assert_eq!(lista.len(), 2);
        assert_eq!(lista[1]["origen"], json!("observado"));
        assert_eq!(lista[1]["huella_gib"], json!(2.25));
        let _ = std::fs::remove_dir_all(carpeta);
    }

    #[test]
    fn la_carga_guarda_como_mucho_cuarenta_puntos() {
        let carpeta = carpeta("cuarenta");
        let ruta = carpeta.join("memoria-modelos.json");
        for i in 0..45 {
            clave().anotar(&ruta, f64::from(i) + 1.0).unwrap();
        }
        let lista = puntos(&ruta);
        assert_eq!(lista.len(), MAX_PUNTOS);
        assert_eq!(lista[MAX_PUNTOS - 1]["huella_gib"], json!(45.0));
        let _ = std::fs::remove_dir_all(carpeta);
    }

    #[test]
    fn un_registro_con_otra_forma_da_la_excepcion_del_original() {
        let carpeta = carpeta("formas");
        let ruta = carpeta.join("memoria-modelos.json");
        let casos = [
            (r#"{"m": []}"#, Err("AttributeError"), "AttributeError"),
            (
                r#"{"m": {"llamacpp": {"puntos": 3}}}"#,
                Err("TypeError"),
                "TypeError",
            ),
            (
                r#"{"m": {"llamacpp": {"puntos": {"a": 1}}}}"#,
                Err("KeyError"),
                "AttributeError",
            ),
            (
                r#"{"m": {"llamacpp": {"puntos": [1]}}}"#,
                Ok(()),
                "AttributeError",
            ),
        ];
        for (texto, al_anotar, al_observar) in casos {
            std::fs::write(&ruta, texto).unwrap();
            assert_eq!(clave().observar(&ruta, 1.0), Err(al_observar), "{texto}");
            assert_eq!(clave().anotar(&ruta, 1.0), al_anotar, "{texto}");
        }
        let _ = std::fs::remove_dir_all(carpeta);
    }

    #[test]
    fn un_archivo_que_solo_lee_python_no_se_toca() {
        let carpeta = carpeta("nan");
        let ruta = carpeta.join("memoria-modelos.json");
        std::fs::write(&ruta, r#"{"m": NaN}"#).unwrap();
        clave().anotar(&ruta, 1.0).unwrap();
        assert_eq!(std::fs::read_to_string(&ruta).unwrap(), r#"{"m": NaN}"#);
        let _ = std::fs::remove_dir_all(carpeta);
    }

    #[test]
    fn los_pesos_solo_cuentan_en_llamacpp_con_mmap() {
        let spec = json!({"motor": "llamacpp", "pesos_gib": 2.5});
        let sin_mmap = json!({"motor": "llamacpp", "pesos_gib": 2.5, "extra_args": ["--no-mmap"]});
        let casos = [
            (json!({"m": spec}), Ok(2.5)),
            (json!({"modelos": {"m": spec}}), Ok(2.5)),
            (json!({"m": sin_mmap}), Ok(0.0)),
            (json!({"m": {"motor": "mlx", "pesos_gib": 2.5}}), Ok(0.0)),
            (
                json!({"m": {"motor": "llamacpp", "pesos_gib": true}}),
                Ok(0.0),
            ),
            (
                json!({"m": {"motor": "llamacpp", "pesos_gib": 3, "extra_args": "x --no-mmap"}}),
                Ok(0.0),
            ),
            (
                json!({"m": {"motor": "llamacpp", "pesos_gib": 3, "extra_args": 3}}),
                Err("TypeError"),
            ),
            (json!({"modelos": null}), Err("AttributeError")),
            (json!({"m": [1]}), Ok(0.0)),
            (json!([1]), Ok(0.0)),
        ];
        for (catalogo, esperado) in casos {
            assert_eq!(pesos_del_catalogo(&catalogo, "m"), esperado, "{catalogo}");
        }
    }

    #[test]
    fn la_generacion_espera_treinta_segundos_y_la_carga_no() {
        let espaciado = Espaciado::default();
        assert!(espaciado.turno("m", Momento::Carga));
        assert!(!espaciado.turno("m", Momento::Generacion));
        assert!(espaciado.turno("m", Momento::Carga));
        assert!(espaciado.turno("otro", Momento::Generacion));
    }

    #[test]
    fn solo_se_mide_un_motor_de_texto_con_contexto_entero() {
        let (ctx, llama) = (json!(4096), json!("llamacpp"));
        assert!(matches!(mide(Some(&ctx), Some(&llama)), Ok(true)));
        assert!(matches!(mide(None, Some(&json!("splash"))), Ok(false)));
        assert!(matches!(mide(Some(&ctx), Some(&json!(""))), Ok(false)));
        assert!(matches!(mide(Some(&ctx), Some(&json!("splash"))), Ok(true)));
        assert!(mide(Some(&ctx), Some(&json!(3))).is_err());
        assert!(mide(Some(&json!("4096")), Some(&llama)).is_err());
        assert!(mide(Some(&json!(4096.5)), Some(&llama)).is_err());
    }
}
