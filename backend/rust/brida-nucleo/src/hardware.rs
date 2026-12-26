//! El perfil de hardware de este Mac, cacheado en `hardware.json` (`gestor_modelos/hardware.py`):
//! chip, RAM, núcleos de GPU, ancho de banda, los techos de wired de la guardia y el wired en
//! reposo. La caché se rehace si falta, tiene más de 24 h o cambian la RAM, la arquitectura o el
//! kernel mayor.

use std::ffi::{CStr, c_void};
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::tabla_procesos::{OpcionesPs, salida_ps};
use crate::{Cerrojo, RutasBrida, json_py, sistema, util};

/// `VERSION_PERFIL`.
const VERSION_PERFIL: f64 = 2.0;
/// `CADUCIDAD_S`: un día.
const CADUCIDAD_S: f64 = 24.0 * 3600.0;
/// `WIRED_REPOSO_DEFECTO_GIB`: el wired de un Mac sin modelos cargados hasta que se mida.
pub const WIRED_REPOSO_DEFECTO_GIB: f64 = 6.0;

/// Ancho de banda de memoria (GB/s) por chip, en el orden de búsqueda de llmfit
/// (AlexsJones/llmfit @495ef55, MIT): «m5 max» va antes que «m5».
const ANCHO_BANDA_APPLE: &[(&str, f64)] = &[
    ("m5 max", 614.0),
    ("m5 pro", 307.0),
    ("m5", 153.6),
    ("m4 ultra", 819.0),
    ("m4 max", 546.0),
    ("m4 pro", 273.0),
    ("m4", 120.0),
    ("m3 ultra", 800.0),
    ("m3 max", 400.0),
    ("m3 pro", 150.0),
    ("m3", 100.0),
    ("m2 ultra", 800.0),
    ("m2 max", 400.0),
    ("m2 pro", 200.0),
    ("m2", 100.0),
    ("m1 ultra", 800.0),
    ("m1 max", 400.0),
    ("m1 pro", 200.0),
    ("m1", 68.0),
];

/// `ancho_banda_gbs(chip)`: la primera entrada de la tabla contenida en el nombre del chip.
#[must_use]
pub fn ancho_banda_gbs(chip: Option<&str>) -> Option<f64> {
    let nombre = chip.unwrap_or_default().to_lowercase();
    ANCHO_BANDA_APPLE
        .iter()
        .find(|(clave, _)| nombre.contains(clave))
        .map(|(_, gbs)| *gbs)
}

/// `perfil()`: el perfil guardado si sigue vigente; si no, uno nuevo, que se guarda (sin escritura
/// sigue valiendo: solo se recalcula la próxima vez). `None` donde el original lanzaría al calcular
/// sus techos.
#[must_use]
pub fn perfil(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let (perfil, nuevo) = leer(rutas)?;
    if nuevo {
        guardar(Path::new(&rutas.estado("hardware.json")), &perfil);
    }
    Some(perfil)
}

/// [`perfil`] sin guardar: el perfil y si es nuevo (hay que guardarlo con [`guardar`]).
#[must_use]
pub fn leer(rutas: &RutasBrida) -> Option<(Map<String, Value>, bool)> {
    let ruta = rutas.estado("hardware.json");
    let guardado = match util::leer_json(Path::new(&ruta)) {
        Some(Value::Object(mapa)) => mapa,
        _ => Map::new(),
    };
    let ram = ram_gib();
    if vigente(&guardado, ram) {
        return Some((con_techos(guardado)?, false));
    }
    Some((con_techos(construir(ram, &guardado))?, true))
}

/// Guarda un perfil nuevo en `ruta` (`hardware.json`); sin escritura sigue valiendo.
pub fn guardar(ruta: &Path, perfil: &Map<String, Value>) {
    let _ = util::guardar_json(ruta, &Value::Object(perfil.clone()), None);
}

/// Las condiciones de `perfil`. Lo que no es un número cuenta como que falta, y el perfil se rehace.
fn vigente(guardado: &Map<String, Value>, ram: f64) -> bool {
    let version = guardado
        .get("version")
        .filter(|v| !v.is_boolean())
        .and_then(Value::as_f64);
    let numero = |clave: &str| guardado.get(clave).and_then(numero);
    let (arquitectura, kernel) = sistema();
    let igual = |clave: &str, actual: Option<String>| {
        guardado.get(clave).unwrap_or(&Value::Null) == &json!(actual)
    };
    version.is_some_and(|v| (v - VERSION_PERFIL).abs() <= f64::EPSILON)
        && numero("ram_gib").is_some_and(|guardada| (guardada - ram).abs() < 0.01)
        && igual("arquitectura", arquitectura)
        && igual("kernel_mayor", kernel)
        && numero("generado").is_some_and(|t| util::reciente(t, CADUCIDAD_S, ahora()))
        // El de una versión anterior no trae el tope de la gráfica.
        && guardado.contains_key("tope_gpu_gib")
        && numero("wired_reposo_gib").is_some()
}

/// El valor si `isinstance(valor, (int, float))`: para Python, un booleano también lo es.
fn numero(valor: &Value) -> Option<f64> {
    (valor.as_bool().map(|b| if b { 1.0 } else { 0.0 })).or_else(|| valor.as_f64())
}

/// `float(valor or 0)`; `None` si `float()` lanzaría.
fn flotante_o_cero(valor: Option<&Value>) -> Option<f64> {
    if !json_py::verdadero(valor) {
        return Some(0.0);
    }
    match valor? {
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        Value::Number(n) => n.as_f64(),
        Value::String(texto) => texto.trim().parse().ok(),
        _ => None,
    }
}

/// `_construir(ram_gib, anterior)`.
fn construir(ram: f64, anterior: &Map<String, Value>) -> Map<String, Value> {
    let chip = ejecutar(&["sysctl", "-n", "machdep.cpu.brand_string"], 5);
    let (mut nucleos, familia) = gpu();
    // El mismo chip no cambia de núcleos: si `system_profiler` no los da, se conservan.
    if nucleos.is_none() && anterior.get("chip").unwrap_or(&Value::Null) == &json!(chip) {
        nucleos = anterior.get("gpu_nucleos").cloned();
    }
    let operativo = metal_operativo();
    let (arquitectura, kernel) = sistema();
    let mut perfil = Map::new();
    perfil.insert("version".into(), json!(2));
    perfil.insert("generado".into(), json!(ahora()));
    perfil.insert("chip".into(), json!(chip));
    perfil.insert("arquitectura".into(), json!(arquitectura));
    perfil.insert("ram_gib".into(), json!(ram));
    perfil.insert("gpu_nucleos".into(), nucleos.unwrap_or(Value::Null));
    perfil.insert(
        "metal".into(),
        json!({"operativo": operativo, "familia": if operativo { familia } else { None }}),
    );
    perfil.insert(
        "ancho_banda_gbs".into(),
        json!(ancho_banda_gbs(chip.as_deref())),
    );
    // Su sitio en el perfil; `con_techos` les da el valor.
    perfil.insert("techo_wired_gib".into(), Value::Null);
    perfil.insert("techo_wired_actual_gib".into(), Value::Null);
    perfil.insert(
        "wired_reposo_gib".into(),
        anterior
            .get("wired_reposo_gib")
            .filter(|v| numero(v).is_some())
            .cloned()
            .unwrap_or_else(|| json!(reposo_estimado(ram))),
    );
    perfil.insert(
        "wired_reposo_medido".into(),
        json!(json_py::verdadero(anterior.get("wired_reposo_medido"))),
    );
    perfil.insert(
        "macos".into(),
        json!(ejecutar(&["sw_vers", "-productVersion"], 5)),
    );
    perfil.insert("kernel_mayor".into(), json!(kernel));
    perfil.insert(
        "tope_gpu_gib".into(),
        json!(tope_medido().map(|tope| json_py::redondear(tope, 1))),
    );
    perfil
}

/// `_reposo_estimado(ram)`: el wired en reposo de un Mac de ese tamaño hasta que se mida.
fn reposo_estimado(ram: f64) -> f64 {
    json_py::redondear(WIRED_REPOSO_DEFECTO_GIB * (ram / 32.0).min(1.0), 1)
}

/// Los techos de la memoria fijada, en GiB.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Techos {
    /// Con un modelo más dentro.
    pub lleno: f64,
    /// La que ya puede haber para meter otro.
    pub previo: f64,
}

/// `techos(ram, tope_gpu, reposo)`: se midieron en un Mac de 24 GiB (19,5 y 16) y escalan con la RAM. Donde la gráfica
/// admite menos, manda ella: su tope es solo para los modelos y a la memoria fijada se le suma la del sistema en reposo.
#[must_use]
pub fn techos(ram: f64, tope_gpu: Option<f64>, reposo: f64) -> Techos {
    let seguro = ram * 19.5 / 24.0;
    let lleno = tope_gpu.map_or(seguro, |tope| seguro.min(tope + reposo));
    Techos {
        lleno: json_py::redondear(lleno, 1),
        previo: json_py::redondear((ram * 16.0 / 24.0).min(lleno), 1),
    }
}

/// `tope_gpu_gib(datos)`: lo que la gráfica puede tener a la vez: el límite puesto en este Mac (`iogpu.wired_limit_mb`, que
/// cambia sin reiniciar) o el que dio Metal al rehacer el perfil. `None` si no se sabe.
#[must_use]
pub fn tope_gpu_gib(perfil: &Map<String, Value>) -> Option<f64> {
    let puesto = if std::env::var_os(GPU_FIJA).is_some() {
        None
    } else {
        sistema::sysctl_u64(c"iogpu.wired_limit_mb").filter(|mb| *mb > 0)
    };
    if let Some(mb) = puesto.and_then(|mb| u32::try_from(mb).ok()) {
        return Some(json_py::redondear(f64::from(mb) / 1024.0, 1));
    }
    perfil
        .get("tope_gpu_gib")
        .filter(|v| v.is_number())
        .and_then(Value::as_f64)
        .filter(|tope| *tope > 0.0)
}

/// `_con_techos(datos)`: el perfil con los techos que valen ahora. `None` si `float()` lanzaría.
fn con_techos(mut perfil: Map<String, Value>) -> Option<Map<String, Value>> {
    let Techos { lleno, previo } = techos(
        flotante_o_cero(perfil.get("ram_gib"))?,
        tope_gpu_gib(&perfil),
        flotante_o_cero(perfil.get("wired_reposo_gib"))?,
    );
    perfil.insert("techo_wired_gib".into(), json!(lleno));
    perfil.insert("techo_wired_actual_gib".into(), json!(previo));
    Some(perfil)
}

/// `_tope_medido()`: el de Metal o, con [`GPU_FIJA`], el que diga su tercera parte.
fn tope_medido() -> Option<f64> {
    match std::env::var_os(GPU_FIJA) {
        None => tope_de_metal(),
        Some(fija) => fija
            .to_string_lossy()
            .split(',')
            .nth(2)?
            .trim()
            .parse()
            .ok(),
    }
}

/// `_ram_gib()`: la RAM exacta en GiB con tres decimales (0.0 si no se puede leer).
#[must_use]
pub fn ram_gib() -> f64 {
    let mut valor: u64 = 0;
    let mut largo = std::mem::size_of::<u64>();
    // SAFETY: el nombre es una cadena C terminada en cero y `valor`/`largo` son un búfer de 8
    // bytes y su tamaño, como pide `sysctlbyname` para un entero de 64 bits.
    let leido = unsafe {
        libc::sysctlbyname(
            c"hw.memsize".as_ptr(),
            std::ptr::from_mut(&mut valor).cast::<c_void>(),
            &raw mut largo,
            std::ptr::null_mut(),
            0,
        )
    };
    if leido != 0 || valor == 0 {
        return 0.0;
    }
    let gib = u32::try_from(valor >> 20).map_or(f64::MAX, f64::from) / 1024.0;
    json_py::redondear(gib, 3)
}

/// (`platform.machine()`, `platform.release().split(".")[0]`), `None` si salen vacíos.
fn sistema() -> (Option<String>, Option<String>) {
    // SAFETY: `utsname` es una estructura de C sin invariantes; `uname` la rellena entera.
    let mut datos: libc::utsname = unsafe { std::mem::zeroed() };
    // SAFETY: `datos` es un `utsname` válido y escribible.
    if unsafe { libc::uname(&raw mut datos) } != 0 {
        return (None, None);
    }
    let texto = |campo: &[libc::c_char]| {
        // SAFETY: `uname` deja cada campo terminado en cero dentro de su tamaño.
        let c = unsafe { CStr::from_ptr(campo.as_ptr()) };
        c.to_string_lossy().into_owned()
    };
    let maquina = texto(&datos.machine);
    let version = texto(&datos.release);
    let mayor = version.split('.').next().unwrap_or_default().to_owned();
    (
        Some(maquina).filter(|m| !m.is_empty()),
        Some(mayor).filter(|m| !m.is_empty()),
    )
}

/// `_ejecutar(orden, espera)`: la salida sin espacios alrededor, o `None` si queda vacía o la
/// orden no se pudo ejecutar a tiempo.
fn ejecutar(orden: &[&str], segundos: u64) -> Option<String> {
    let opciones = OpcionesPs {
        plazo: Duration::from_secs(segundos),
        ..OpcionesPs::default()
    };
    let salida = salida_ps(orden, &opciones).ok()?;
    Some(salida.trim().to_owned()).filter(|s| !s.is_empty())
}

/// `GPU_FIJA`: `<núcleos>,<familia Metal>` en lugar de `system_profiler` (pruebas y arneses).
const GPU_FIJA: &str = "BRIDA_HARDWARE_GPU";
/// `GPU_CARPETA`: otra carpeta para la caché de la máquina (pruebas).
const GPU_CARPETA: &str = "BRIDA_HARDWARE_CACHE_DIR";
/// `GPU_INTERVALO_S`: como mucho una llamada real cada diez minutos por arranque.
const GPU_INTERVALO_S: f64 = 600.0;
/// `ORDEN_GPU`.
const ORDEN_GPU: [&str; 3] = ["system_profiler", "SPDisplaysDataType", "-json"];

/// `_salida_fija(valor)`: la salida de `system_profiler` de `<núcleos>,<familia>`.
fn salida_fija(valor: &str) -> String {
    let (nucleos, familia) = valor.split_once(',').unwrap_or((valor, ""));
    let mut gpu = Map::new();
    if !nucleos.trim().is_empty() {
        gpu.insert("sppci_cores".into(), json!(nucleos.trim()));
    }
    if !familia.trim().is_empty() {
        gpu.insert(
            "spdisplays_mtlgpufamilysupport".into(),
            json!(familia.trim()),
        );
    }
    json!({"SPDisplaysDataType": [gpu]}).to_string()
}

/// `_arranque()`: `kern.boottime` en segundos.
fn arranque() -> Option<i64> {
    // SAFETY: `timeval` es una estructura de C sin invariantes.
    let mut valor: libc::timeval = unsafe { std::mem::zeroed() };
    let mut largo = std::mem::size_of::<libc::timeval>();
    // SAFETY: el nombre es una cadena C terminada en cero; `valor`/`largo` son el búfer de un
    // `timeval` y su tamaño, como pide `sysctlbyname` para `kern.boottime`.
    let leido = unsafe {
        libc::sysctlbyname(
            c"kern.boottime".as_ptr(),
            std::ptr::from_mut(&mut valor).cast::<c_void>(),
            &raw mut largo,
            std::ptr::null_mut(),
            0,
        )
    };
    (leido == 0).then_some(valor.tv_sec)
}

/// `_carpeta_gpu()`: la carpeta compartida de la caché, propia del usuario, sin enlaces y sin
/// escritura de otros; si no, `None`.
fn carpeta_gpu() -> Option<PathBuf> {
    // SAFETY: `getuid` no falla ni recibe argumentos.
    let uid = unsafe { libc::getuid() };
    let carpeta = std::env::var_os(GPU_CARPETA)
        .filter(|c| !c.is_empty())
        .map_or_else(
            || PathBuf::from(format!("/private/tmp/brida-hardware-{uid}")),
            PathBuf::from,
        );
    match std::fs::DirBuilder::new().mode(0o700).create(&carpeta) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(_) => return None,
    }
    let info = std::fs::symlink_metadata(&carpeta).ok()?;
    (info.is_dir() && info.uid() == uid && info.mode() & 0o022 == 0).then_some(carpeta)
}

/// `_salida_gpu()`: la salida de `system_profiler SPDisplaysDataType -json`, fija, de la caché de
/// la máquina o, como mucho una vez cada [`GPU_INTERVALO_S`] por arranque, de la llamada real.
/// `system_profiler` pregunta a `WindowServer`: una ráfaga de llamadas lo tumbó. Sin caché
/// utilizable no se llama.
fn salida_gpu() -> Option<String> {
    if let Some(fija) = std::env::var_os(GPU_FIJA) {
        return Some(salida_fija(&fija.to_string_lossy()));
    }
    let carpeta = carpeta_gpu()?;
    salida_limitada(&carpeta, arranque(), || ejecutar(&ORDEN_GPU, 15))
}

/// La salida guardada en `carpeta` si es de este arranque y de hace menos de
/// [`GPU_INTERVALO_S`]; si no, con el cerrojo de la carpeta, la de `llamar`, que se guarda.
fn salida_limitada(
    carpeta: &Path,
    arranque: Option<i64>,
    llamar: impl FnOnce() -> Option<String>,
) -> Option<String> {
    let ruta = carpeta.join("gpu.json");
    let guardada = || {
        let Some(Value::Object(d)) = util::leer_json(&ruta) else {
            return None;
        };
        if d.get("arranque").unwrap_or(&Value::Null) != &json!(arranque) {
            return None;
        }
        let leida = d.get("t").filter(|t| t.is_number())?.as_f64()?;
        if !util::reciente(leida, GPU_INTERVALO_S, ahora()) {
            return None;
        }
        d.get("salida").and_then(Value::as_str).map(str::to_owned)
    };
    if let Some(salida) = guardada() {
        return Some(salida);
    }
    let _cerrojo = Cerrojo::tomar(&carpeta.join("gpu.lock")).ok()?;
    // Quien tenía el cerrojo acaba de llamar: se reutiliza.
    if let Some(salida) = guardada() {
        return Some(salida);
    }
    let salida = llamar().unwrap_or_default();
    let _ = util::guardar_json(
        &ruta,
        &json!({"arranque": arranque, "t": ahora(), "salida": salida}),
        Some(0o600),
    );
    Some(salida)
}

/// `_gpu()`: (núcleos, familia de Metal) de la primera GPU de `system_profiler` (ver
/// [`salida_gpu`]).
fn gpu() -> (Option<Value>, Option<String>) {
    let crudo = salida_gpu().filter(|s| !s.trim().is_empty());
    let datos = crudo.and_then(|c| serde_json::from_str::<Value>(&c).ok());
    let Some(primera) = datos
        .as_ref()
        .and_then(Value::as_object)
        .and_then(|d| d.get("SPDisplaysDataType"))
        .and_then(Value::as_array)
        .and_then(|lista| lista.first())
    else {
        return (None, None);
    };
    let Some(gpu) = primera.as_object() else {
        return (None, None);
    };
    let nucleos = match gpu.get("sppci_cores") {
        None | Some(Value::Null) => None,
        Some(Value::Number(n)) if n.is_i64() => Some(Value::from(n.as_i64())),
        Some(Value::String(texto)) => match texto.trim().parse::<i64>() {
            Ok(n) => Some(Value::from(n)),
            Err(_) => return (None, None),
        },
        Some(_) => return (None, None),
    };
    let familia = gpu
        .get("spdisplays_mtlgpufamilysupport")
        .filter(|f| json_py::verdadero(Some(f)))
        .map(|f| {
            f.as_str()
                .map_or_else(|| f.to_string(), str::to_owned)
                .replace("spdisplays_", "")
        });
    (nucleos, familia)
}

/// Una función de una biblioteca del sistema, o `None` si no está.
fn simbolo(biblioteca: &CStr, nombre: &CStr) -> Option<*mut c_void> {
    // SAFETY: es una cadena C terminada en cero; `dlopen` devuelve nulo si falla.
    let manejador = unsafe { libc::dlopen(biblioteca.as_ptr(), libc::RTLD_LAZY) };
    if manejador.is_null() {
        return None;
    }
    // SAFETY: el manejador es de una biblioteca abierta y el nombre, una cadena C; `dlsym` devuelve nulo si falla.
    let simbolo = unsafe { libc::dlsym(manejador, nombre.as_ptr()) };
    (!simbolo.is_null()).then_some(simbolo)
}

/// El dispositivo por defecto de Metal como dirección, o 0 si no hay. Se pide una vez por proceso y no se suelta.
fn grafica() -> usize {
    static GRAFICA: OnceLock<usize> = OnceLock::new();
    *GRAFICA.get_or_init(|| {
        let Some(crear) = simbolo(
            c"/System/Library/Frameworks/Metal.framework/Metal",
            c"MTLCreateSystemDefaultDevice",
        ) else {
            return 0;
        };
        // SAFETY: `MTLCreateSystemDefaultDevice` no recibe argumentos y devuelve un puntero (`id<MTLDevice>` o nulo); el
        // símbolo es esa función de Metal.
        let crear: extern "C" fn() -> *mut c_void = unsafe { std::mem::transmute(crear) };
        crear().addr()
    })
}

/// `metal()["operativo"]`: Metal da un dispositivo por defecto.
fn metal_operativo() -> bool {
    grafica() != 0
}

/// `_tope_de_metal()`: `recommendedMaxWorkingSetSize` en GiB, lo que macOS deja tener a la vez a la gráfica de este Mac.
fn tope_de_metal() -> Option<f64> {
    const OBJC: &CStr = c"/usr/lib/libobjc.dylib";
    let grafica = grafica();
    if grafica == 0 {
        return None;
    }
    let (registrar, enviar) = (
        simbolo(OBJC, c"sel_registerName")?,
        simbolo(OBJC, c"objc_msgSend")?,
    );
    // SAFETY: `sel_registerName` recibe una cadena C y devuelve el selector.
    let registrar: extern "C" fn(*const libc::c_char) -> *mut c_void =
        unsafe { std::mem::transmute(registrar) };
    // SAFETY: `objc_msgSend` se llama con la forma del método que se le nombra abajo:
    // `- (uint64_t)recommendedMaxWorkingSetSize`, sin argumentos. `grafica` es un `id<MTLDevice>` vivo.
    let enviar: extern "C" fn(usize, *mut c_void) -> u64 = unsafe { std::mem::transmute(enviar) };
    let bytes = enviar(grafica, registrar(c"recommendedMaxWorkingSetSize".as_ptr()));
    let mib = u32::try_from(bytes >> 20).ok().filter(|mib| *mib > 0)?;
    Some(f64::from(mib) / 1024.0)
}

fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    #[test]
    fn la_gpu_fija_no_llama_a_system_profiler() {
        let leer =
            |valor: &str| -> Value { serde_json::from_str(&salida_fija(valor)).expect("json") };
        assert_eq!(
            leer("40,metal4"),
            json!({"SPDisplaysDataType": [{"sppci_cores": "40",
                                           "spdisplays_mtlgpufamilysupport": "metal4"}]})
        );
        assert_eq!(
            leer(" 10 "),
            json!({"SPDisplaysDataType": [{"sppci_cores": "10"}]})
        );
        assert_eq!(leer(""), json!({"SPDisplaysDataType": [{}]}));
    }

    #[test]
    fn cincuenta_consultas_llaman_una_sola_vez() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let tmp = TempDir::nuevo("hardware-gpu");
        let llamadas = AtomicUsize::new(0);
        let llamar = || {
            llamadas.fetch_add(1, Ordering::SeqCst);
            std::thread::sleep(std::time::Duration::from_millis(50));
            Some("{\"SPDisplaysDataType\": []}".to_owned())
        };
        std::thread::scope(|hilos| {
            for _ in 0..50 {
                hilos.spawn(|| {
                    assert_eq!(
                        salida_limitada(&tmp.ruta, Some(7), llamar).as_deref(),
                        Some("{\"SPDisplaysDataType\": []}")
                    );
                });
            }
        });
        assert_eq!(llamadas.load(Ordering::SeqCst), 1);
        // Otro arranque, o una lectura de hace más de diez minutos, vuelve a llamar.
        salida_limitada(&tmp.ruta, Some(8), llamar);
        assert_eq!(llamadas.load(Ordering::SeqCst), 2);
        let vieja = json!({"arranque": 8, "t": ahora() - 601.0, "salida": "x"});
        util::guardar_json(&tmp.ruta.join("gpu.json"), &vieja, None).expect("semilla");
        salida_limitada(&tmp.ruta, Some(8), llamar);
        assert_eq!(llamadas.load(Ordering::SeqCst), 3);
    }

    #[test]
    fn el_ancho_de_banda_busca_el_chip_mas_concreto_primero() {
        assert_eq!(ancho_banda_gbs(Some("Apple M5 Max")), Some(614.0));
        assert_eq!(ancho_banda_gbs(Some("Apple M5")), Some(153.6));
        assert_eq!(ancho_banda_gbs(Some("Intel Core i9")), None);
        assert_eq!(ancho_banda_gbs(None), None);
    }

    #[test]
    fn los_techos_escalan_con_la_ram_y_los_baja_la_grafica() {
        let techos = |ram, tope| {
            let Techos { lleno, previo } = techos(ram, tope, 3.2);
            (lleno, previo)
        };
        assert_eq!(techos(24.0, None), (19.5, 16.0));
        assert_eq!(techos(128.0, Some(107.5)), (104.0, 85.3));
        assert_eq!(techos(128.0, Some(60.0)), (63.2, 63.2));
    }

    #[test]
    fn un_perfil_sin_el_tope_de_la_grafica_se_rehace() {
        let tmp = TempDir::nuevo("hardware-tope");
        let rutas = rutas_prueba(&tmp.ruta);
        let (arquitectura, kernel) = sistema();
        let anterior = json!({"version": 2, "generado": ahora(), "ram_gib": ram_gib(), "arquitectura": arquitectura,
            "kernel_mayor": kernel, "wired_reposo_gib": 3.2, "wired_reposo_medido": true});
        util::guardar_json(Path::new(&rutas.estado("hardware.json")), &anterior, None)
            .expect("semilla");
        let (nuevo, rehecho) = leer(&rutas).expect("perfil");
        assert!(rehecho && nuevo.contains_key("tope_gpu_gib"));
        assert_eq!(nuevo.get("wired_reposo_gib"), Some(&json!(3.2)));
    }

    #[test]
    fn un_perfil_vigente_no_se_rehace_y_uno_caducado_conserva_el_wired_medido() {
        let tmp = TempDir::nuevo("hardware");
        let rutas = rutas_prueba(&tmp.ruta);
        let ruta = rutas.estado("hardware.json");
        let (arquitectura, kernel) = sistema();
        let vigente = json!({"version": 2, "generado": ahora(), "ram_gib": ram_gib(),
            "arquitectura": arquitectura, "kernel_mayor": kernel, "marca": "guardado", "tope_gpu_gib": null,
            "wired_reposo_gib": 6.0});
        util::guardar_json(Path::new(&ruta), &vigente, None).expect("semilla");
        assert_eq!(
            perfil(&rutas).and_then(|p| p.get("marca").cloned()),
            Some(json!("guardado"))
        );
        let caducado = json!({"version": 2, "generado": 1.0, "ram_gib": ram_gib(),
            "wired_reposo_gib": 9.5, "wired_reposo_medido": true});
        util::guardar_json(Path::new(&ruta), &caducado, None).expect("semilla");
        let nuevo = perfil(&rutas).expect("perfil");
        assert_eq!(nuevo.get("wired_reposo_gib"), Some(&json!(9.5)));
        assert_eq!(nuevo.get("wired_reposo_medido"), Some(&json!(true)));
        assert!(nuevo.get("marca").is_none());
        let roto = json!({"version": 2, "ram_gib": "no es un número"});
        util::guardar_json(Path::new(&ruta), &roto, None).expect("semilla");
        let rehecho = perfil(&rutas).expect("lo que no es un número cuenta como que falta");
        assert_eq!(rehecho.get("ram_gib"), Some(&json!(ram_gib())));
        let sin_reposo = json!({"version": 2, "generado": ahora(), "ram_gib": ram_gib(), "arquitectura": sistema().0,
            "kernel_mayor": sistema().1, "tope_gpu_gib": null, "wired_reposo_gib": null});
        util::guardar_json(Path::new(&ruta), &sin_reposo, None).expect("semilla");
        let nuevo = perfil(&rutas).expect("perfil");
        assert!(nuevo["wired_reposo_gib"].is_number(), "se estima");
    }
}
