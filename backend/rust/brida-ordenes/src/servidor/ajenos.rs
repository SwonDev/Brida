//! Los servidores de modelos que no son el de la instancia: `otros_llama_servers`, la espera a que
//! otra aplicación suelte su modelo (`esperar_apps_que_liberan`), `instancia_de` y, al cargar, la
//! convivencia con 64 GiB o más y el «hay otro modelo cargado» de un servidor que no es de ninguna
//! instancia.
//!
//! La persona puede declarar aplicaciones con motor propio que saben ceder su modelo
//! ([`declaraciones::apps_que_liberan`]). Antes de tomar el cerrojo global se le pide a la que tenga
//! uno, con una notificación distribuida de macOS, que lo libere, y se espera a que su motor
//! desaparezca y el wired se asiente. Nunca se le manda una señal.

use std::ffi::{CStr, CString, c_char, c_void};
use std::time::{Duration, Instant};

use brida_nucleo::declaraciones::{self, App};
use brida_nucleo::tabla_procesos::{self, OpcionesPs};
use regex::Regex;

use brida_nucleo::{cantidades, idioma, json_py};
use serde_json::Value;

use super::asegurar::texto_de;
use super::gestor::{Fallo, Gestor, Hermana};
use super::liberar::{self, Registro};
use super::motivo;
use super::prever::{self, Mundo, Techos};
use crate::http_local::{self, Peticion, SinRespuesta};
use crate::py;

/// `SERVIDORES_DE_MODELOS`, que se buscan con `pgrep -x`.
pub(super) const SERVIDORES_DE_MODELOS: [&str; 2] = ["llama-server", "mlx-serve"];

/// `BINARIO_UZU`.
pub(super) const BINARIO_UZU: &str = "mirai-aarch64-apple-darwin";

/// Las invocaciones informativas (`--version`, `--list-devices`…), que no cargan modelo.
const INFORMATIVAS: [&str; 6] = [
    "--version",
    "--help",
    "-h",
    "--list-devices",
    "--usage",
    "--completion-bash",
];

/// Un servidor de modelos vivo que no es el de la instancia: su PID y su línea de órdenes sin los
/// espacios de los extremos.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Ajeno {
    pub(super) pid: u32,
    pub(super) cmd: String,
}

/// `otros_llama_servers()`: los `llama-server` y `mlx-serve` vivos, y los servidores de MTPLX,
/// Sushi y uzu, que no son el backend propio (ni por PID ni por su `--port`) ni una invocación
/// informativa. Primero se buscan todos los PID y después se lee la línea de órdenes de cada uno.
pub(super) fn otros_llama_servers(gestor: &Gestor) -> Vec<Ajeno> {
    let propio = gestor.pid().map(|pid| pid.to_string());
    let pgrep = OpcionesPs {
        plazo: Duration::from_secs(5),
        ..OpcionesPs::default()
    };
    let mut pids: Vec<String> = Vec::new();
    for nombre in SERVIDORES_DE_MODELOS {
        pids.extend(tabla_procesos::pids_de_nombre(nombre, &pgrep));
    }
    pids.extend(pids_mtplx());
    pids.extend(pids_servidor("sushi", "serve|run"));
    pids.extend(pids_servidor(BINARIO_UZU, "server"));
    let ps = OpcionesPs {
        plazo: Duration::from_secs(5),
        ..OpcionesPs::default()
    };
    let mut salida = Vec::new();
    for pid in pids {
        if Some(&pid) == propio.as_ref() {
            continue;
        }
        // `int(pid)` en `salida_ps_pid`: lo que no es un PID se salta. Un PID negativo o 0, que
        // Python aceptaría, también: una señal a él alcanzaría a un grupo de procesos entero.
        let Some(numero) = pid.parse::<u32>().ok().filter(|n| *n > 0) else {
            continue;
        };
        let cmd = tabla_procesos::orden_de(numero, "ps", &ps);
        if let Some(ajeno) = ajeno(numero, &cmd, gestor.puerto_backend()) {
            salida.push(ajeno);
        }
    }
    salida
}

/// La búsqueda que necesita [`esperar_apps_que_liberan`]: sin aplicaciones declaradas no hay a quién avisar ni qué mirar.
pub(super) fn primera_busqueda(gestor: &Gestor) -> Vec<Ajeno> {
    if declaraciones::apps_que_liberan(gestor.rutas()).is_empty() {
        return Vec::new();
    }
    otros_llama_servers(gestor)
}

/// Un servidor con su línea de órdenes `cmd`, si no es el backend de la instancia (que escucha en
/// `puerto_backend`) ni una invocación informativa.
fn ajeno(pid: u32, cmd: &str, puerto_backend: u16) -> Option<Ajeno> {
    if cmd.contains(&format!("--port {puerto_backend}")) {
        return None;
    }
    let limpia = cmd.trim_matches(py::espacio);
    let rodeada = format!(" {limpia} ");
    if INFORMATIVAS
        .iter()
        .any(|x| rodeada.contains(&format!(" {x} ")))
    {
        return None;
    }
    Some(Ajeno {
        pid,
        cmd: limpia.to_owned(),
    })
}

/// `pids_mtplx()`: MTPLX es Python y no se ve con `pgrep -x`; de los que casan, los que son Python.
fn pids_mtplx() -> Vec<String> {
    let Ok(pids) = tabla_procesos::pids_de_patrones(
        &[r"mtplx (serve|start)|-m mtplx|mtplx\.(server|daemon)"],
        &OpcionesPs::default(),
    ) else {
        return Vec::new();
    };
    let ps = OpcionesPs {
        plazo: Duration::from_secs(5),
        ..OpcionesPs::default()
    };
    pids.into_iter()
        .filter(|pid| {
            pid.parse::<u32>()
                .is_ok_and(|n| tabla_procesos::programa_de(n, "ps", &ps).contains("ython"))
        })
        .collect()
}

/// `_pids_servidor(binario, subcomandos)`: los que casan con `<binario> (<subcomandos>)` y cuyo
/// ejecutable es `binario` con uno de esos subcomandos (no una shell que mencione el texto).
fn pids_servidor(binario: &str, subcomandos: &str) -> Vec<String> {
    let patron = format!("{} ({subcomandos})", regex::escape(binario));
    let Ok(pids) = tabla_procesos::pids_de_patrones(&[&patron], &OpcionesPs::default()) else {
        return Vec::new();
    };
    let Ok(orden) = Regex::new(&format!(r"(?:^|/){binario}\s+(?:{subcomandos})\b")) else {
        return Vec::new();
    };
    let ps = OpcionesPs {
        plazo: Duration::from_secs(5),
        ..OpcionesPs::default()
    };
    pids.into_iter()
        .filter(|pid| {
            let Ok(n) = pid.parse::<u32>() else {
                return false;
            };
            let comm = tabla_procesos::programa_de(n, "/bin/ps", &ps);
            let cmd = tabla_procesos::orden_de(n, "/bin/ps", &ps);
            let comm = comm.trim_matches(py::espacio);
            comm.rsplit('/').next() == Some(binario) && orden.is_match(&cmd)
        })
        .collect()
}

/// `instancia_de(cmd)`: la otra instancia cuyo backend es este servidor (`--port <backend>` seguido
/// de un espacio, el `\s` de Python, o del final).
pub(super) fn instancia_de<'h>(hermanas: &'h [Hermana], cmd: &str) -> Option<&'h Hermana> {
    hermanas.iter().find(|h| en_puerto(cmd, h.backend.into()))
}

/// Si la línea de órdenes dice `--port <puerto>`, seguido de un espacio o del final.
fn en_puerto(cmd: &str, puerto: i64) -> bool {
    let marca = format!("--port {puerto}");
    cmd.match_indices(&marca).any(|(i, _)| {
        cmd[i + marca.len()..]
            .chars()
            .next()
            .is_none_or(py::espacio)
    })
}

/// `_modelo_en(cmd, puertos)`: el modelo de `puertos` que sirve el proceso de esa orden.
fn modelo_en<'p>(cmd: &str, puertos: &'p [(i64, String)]) -> Option<&'p str> {
    puertos
        .iter()
        .find(|(puerto, _)| en_puerto(cmd, *puerto))
        .map(|(_, ident)| ident.as_str())
}

/// `_estorba_un_servicio(ident, sin)`: el motivo si hay encendido un servicio de Brida que se puede apagar, salvo los
/// de `sin`, y el Mac solo admite un modelo a la vez.
pub(super) fn estorba_un_servicio(
    (gestor, mundo): (&Gestor, &Mundo<'_>),
    ident: &str,
    (ram, sin): (f64, &[&str]),
) -> Option<String> {
    if ram >= 64.0 {
        return None;
    }
    let puertos = liberar::puertos_apagables(mundo).ok()?;
    otros_llama_servers(gestor)
        .iter()
        .filter_map(|a| modelo_en(&a.cmd, &puertos))
        .find(|otro| !sin.contains(otro))
        .map(|otro| sigue_encendido(gestor, ident, otro))
}

/// Por qué no entra `ident`: `otro`, que es de Brida, está encendido y no se puede apagar.
fn sigue_encendido(gestor: &Gestor, ident: &str, otro: &str) -> String {
    let codigo = idioma::resolver(gestor.rutas().entorno());
    let valores = [("modelo", ident), ("otro", otro)];
    idioma::texto("modelo_encendido", codigo, &valores)
}

/// Lo que `esperar_apps_que_liberan` necesita del sistema; las pruebas lo sustituyen.
pub(super) trait Sistema {
    /// `otros_llama_servers()`.
    fn otros(&self) -> Vec<Ajeno>;
    /// El padre y el ejecutable de un proceso, con libproc (`proc_pidinfo` + `proc_pidpath`), sin
    /// lanzar `/bin/ps`.
    fn padre_y_nombre(&self, pid: i64) -> Option<(i64, String)>;
    /// `wired_gib()`.
    fn wired(&self) -> Option<f64>;
    /// `avisar_para_liberar(aviso)`: `Err` con el texto de la excepción del original.
    fn avisar(&self, aviso: &str) -> Result<(), String>;
    /// `gestor.esperar_a_que_baje_el_wired(base)`.
    fn esperar_wired(&self, base: f64) -> bool;
}

/// Si la `ruta` que da el sistema es la `declarada`. Acepta la literal y la canónica: con la
/// aplicación detrás de un enlace simbólico, el lanzador registra la literal y libproc
/// (`proc_pidpath`) da la real.
fn misma_ruta(ruta: &str, declarada: &str) -> bool {
    ruta == declarada
        || std::fs::canonicalize(declarada)
            .is_ok_and(|canonica| canonica == std::path::Path::new(ruta))
}

/// Si la `ruta` está dentro del `paquete` (`/Applications/Ejemplo.app`), por su ruta literal o la real.
fn dentro_de(ruta: &str, paquete: &str) -> bool {
    let dentro = |base: &str| ruta.strip_prefix(base).is_some_and(|r| r.starts_with('/'));
    dentro(paquete)
        || std::fs::canonicalize(paquete).is_ok_and(|real| real.to_str().is_some_and(dentro))
}

/// `app_del_motor(pid, apps)`: la aplicación declarada que lanzó este motor. Su proceso es el padre
/// y, si va dentro de una `.app`, el abuelo es de la misma: un proceso que se quedó sin su
/// aplicación ya no atiende avisos.
fn app_del_motor<'a>(sistema: &dyn Sistema, pid: u32, apps: &'a [App]) -> Option<&'a App> {
    let (padre, _) = sistema.padre_y_nombre(i64::from(pid))?;
    let (abuelo, lanzador) = sistema.padre_y_nombre(padre)?;
    let app = apps.iter().find(|a| misma_ruta(&lanzador, &a.proceso))?;
    let Some(paquete) = app.paquete() else {
        return Some(app);
    };
    let (_, aplicacion) = sistema.padre_y_nombre(abuelo)?;
    dentro_de(&aplicacion, paquete).then_some(app)
}

/// Las aplicaciones declaradas con un motor entre los `ajenos`, cada una una vez.
fn ocupadas<'a>(sistema: &dyn Sistema, ajenos: &[Ajeno], apps: &'a [App]) -> Vec<&'a App> {
    let mut salida: Vec<&App> = Vec::new();
    for ajeno in ajenos {
        if let Some(app) = app_del_motor(sistema, ajeno.pid, apps)
            && !salida.contains(&app)
        {
            salida.push(app);
        }
    }
    salida
}

/// `esperar_apps_que_liberan()`, con `primera` como su primera búsqueda de servidores ajenos.
/// `Ok(None)` si se puede seguir y `Ok(Some(motivo))` si no (el `TimeoutError` del original). Se
/// espera fuera del cerrojo global: el modelo visual también puede necesitarlo.
fn esperar_apps(
    sistema: &dyn Sistema,
    apps: &[App],
    primera: &[Ajeno],
    limite: Duration,
) -> Result<Option<String>, Fallo> {
    let primeras = ocupadas(sistema, primera, apps);
    let Some(una) = primeras.first() else {
        return Ok(None);
    };
    let Some(base) = sistema.wired() else {
        return Ok(Some(liberar::SIN_MEDIDA.into()));
    };
    for app in &primeras {
        sistema.avisar(&app.aviso).map_err(Fallo::Lanza)?;
    }
    let mut ultima = una.nombre();
    let fin = Instant::now() + limite;
    while Instant::now() < fin {
        let quedan = ocupadas(sistema, &sistema.otros(), apps);
        let Some(app) = quedan.first() else {
            if !sistema.esperar_wired(base) {
                return Ok(Some(format!(
                    "{} no liberó su memoria a tiempo",
                    una.nombre()
                )));
            }
            return Ok(None);
        };
        ultima = app.nombre();
        std::thread::sleep(Duration::from_millis(250));
    }
    Ok(Some(format!(
        "{ultima} sigue procesando; vuelve a intentarlo cuando termine"
    )))
}

/// [`esperar_apps`] con el sistema de verdad y lo que la persona ha declarado.
pub(super) fn esperar_apps_que_liberan(
    gestor: &Gestor,
    primera: &[Ajeno],
    limite: Duration,
) -> Result<Option<String>, Fallo> {
    let apps = declaraciones::apps_que_liberan(gestor.rutas());
    esperar_apps(&Real { gestor }, &apps, primera, limite)
}

/// El sistema de verdad.
struct Real<'g> {
    gestor: &'g Gestor,
}

impl Sistema for Real<'_> {
    fn otros(&self) -> Vec<Ajeno> {
        otros_llama_servers(self.gestor)
    }

    fn padre_y_nombre(&self, pid: i64) -> Option<(i64, String)> {
        let pid = u32::try_from(pid).ok()?;
        brida_nucleo::libproc::padre_y_ruta(pid)
    }

    fn wired(&self) -> Option<f64> {
        liberar::wired(&self.gestor.registro())
    }

    fn avisar(&self, aviso: &str) -> Result<(), String> {
        avisar_para_liberar(aviso)
    }

    fn esperar_wired(&self, base: f64) -> bool {
        super::asegurar::esperar_wired(self.gestor, base, 45)
    }
}

/// `avisar_para_liberar(aviso)`: publica en el centro de notificaciones distribuido el aviso de ceder
/// el modelo, sin señales a procesos ni interrumpir inferencias. Los errores llevan el texto de la
/// excepción del original.
fn avisar_para_liberar(aviso: &str) -> Result<(), String> {
    type Centro = unsafe extern "C" fn() -> *const c_void;
    type CrearTexto = unsafe extern "C" fn(*const c_void, *const c_char, u32) -> *const c_void;
    type Publicar =
        unsafe extern "C" fn(*const c_void, *const c_void, *const c_void, *const c_void, u8);
    type Soltar = unsafe extern "C" fn(*const c_void);
    /// `kCFStringEncodingUTF8`.
    const UTF8: u32 = 0x0800_0100;

    let sin_preparar = "RuntimeError: no se pudo preparar el aviso a la otra aplicación";
    let aviso = CString::new(aviso).map_err(|_| sin_preparar.to_owned())?;
    let ruta = c"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
    // SAFETY: la ruta es una cadena C terminada en cero; `dlopen` devuelve nulo si falla.
    let biblioteca = unsafe { libc::dlopen(ruta.as_ptr(), libc::RTLD_LAZY) };
    if biblioteca.is_null() {
        return Err(format!("OSError: dlopen({}) falló", ruta.to_string_lossy()));
    }
    let simbolo = |nombre: &CStr| -> Result<*mut c_void, String> {
        // SAFETY: `biblioteca` es un manejador válido y el nombre, una cadena C terminada en cero.
        let puntero = unsafe { libc::dlsym(biblioteca, nombre.as_ptr()) };
        if puntero.is_null() {
            Err(format!(
                "AttributeError: dlsym({}) falló",
                nombre.to_string_lossy()
            ))
        } else {
            Ok(puntero)
        }
    };
    let centro = simbolo(c"CFNotificationCenterGetDistributedCenter")?;
    let crear = simbolo(c"CFStringCreateWithCString")?;
    let publicar = simbolo(c"CFNotificationCenterPostNotification")?;
    let soltar = simbolo(c"CFRelease")?;
    // SAFETY: cada símbolo es la función de CoreFoundation de ese nombre, con la firma de C
    // declarada arriba (la misma que el original da a `ctypes`).
    let centro: Centro = unsafe { std::mem::transmute::<*mut c_void, Centro>(centro) };
    // SAFETY: como arriba.
    let crear: CrearTexto = unsafe { std::mem::transmute::<*mut c_void, CrearTexto>(crear) };
    // SAFETY: como arriba.
    let publicar: Publicar = unsafe { std::mem::transmute::<*mut c_void, Publicar>(publicar) };
    // SAFETY: como arriba.
    let soltar: Soltar = unsafe { std::mem::transmute::<*mut c_void, Soltar>(soltar) };
    // SAFETY: asignador por defecto (nulo) y una cadena C terminada en cero en UTF-8.
    let nombre = unsafe { crear(std::ptr::null(), aviso.as_ptr(), UTF8) };
    if nombre.is_null() {
        return Err(sin_preparar.into());
    }
    // SAFETY: el centro distribuido no recibe argumentos y devuelve el centro compartido.
    let distribuido = unsafe { centro() };
    // SAFETY: `distribuido` es el centro de CoreFoundation y `nombre`, un CFString válido; objeto y
    // datos van nulos, y la entrega es inmediata.
    unsafe { publicar(distribuido, nombre, std::ptr::null(), std::ptr::null(), 1) };
    // SAFETY: `nombre` lo creó `CFStringCreateWithCString` y se suelta una sola vez.
    unsafe { soltar(nombre) };
    Ok(())
}

/// Lo que decide la regla de un modelo a la vez con los servidores ajenos que quedan.
pub(super) enum Decision {
    /// No hay ninguno, o conviven.
    Seguir,
    /// «hay otro modelo cargado…»: uno que no es de ninguna instancia.
    Extrano(String),
    /// Los modelos de otras instancias, que tienen que soltarlo ([`soltar_hermano`]).
    Hermanos(Vec<(Hermana, Ajeno)>),
}

/// Lo que pesa el modelo que se carga y lo que ocupa el que se va a parar, para ver si conviven.
pub(super) struct Carga<'a> {
    pub(super) ident: &'a str,
    /// `memoria_estimada_gib(ident, spec)`.
    pub(super) pedira: f64,
    pub(super) origen: &'a str,
    /// Lo que se descuenta del wired por el modelo cargado, si se va a cambiar por otro.
    pub(super) saliente: Option<f64>,
}

/// Con los servidores `ajenos` vivos: con 64 GiB o más de RAM conviven si el wired resultante cabe
/// bajo el techo; si no, uno que no es de ninguna instancia lo impide y los de otras instancias
/// tienen que soltar su modelo (el último que pide manda).
pub(super) fn decidir(
    gestor: &Gestor,
    carga: &Carga<'_>,
    ajenos: Vec<Ajeno>,
    (ram, techos): (f64, Option<Techos>),
) -> Decision {
    if ajenos.is_empty() {
        return Decision::Seguir;
    }
    if ram >= 64.0
        && let Some(medida) = liberar::wired(&gestor.registro())
    {
        let base = carga
            .saliente
            .map_or(medida, |saliente| (medida - saliente).max(0.0));
        let cabe = prever::motivo_no_cabe(
            carga.ident,
            (base, "conviviendo"),
            carga.pedira,
            carga.origen,
            techos,
        )
        .is_none();
        if cabe {
            gestor.log(&format!(
                "{} cabe junto a {} modelo(s) de otros (wired {} + {}): conviven",
                carga.ident,
                ajenos.len(),
                cantidades::cifra(base, "es"),
                cantidades::memoria(carga.pedira, "es")
            ));
            return Decision::Seguir;
        }
    }
    let hermanas = gestor.hermanas();
    if let Some(extrano) = ajenos
        .iter()
        .find(|a| instancia_de(&hermanas, &a.cmd).is_none())
    {
        let corto: String = extrano.cmd.chars().take(110).collect();
        gestor.log(&format!(
            "hay otro modelo cargado (pid {}) y no caben los dos en memoria: {corto}",
            extrano.pid
        ));
        let servicios = liberar::puertos_de_servicios(&gestor.catalogo());
        let suyo = servicios
            .as_deref()
            .map_or(None, |s| modelo_en(&extrano.cmd, s));
        return Decision::Extrano(suyo.map_or_else(
            || {
                let codigo = idioma::resolver(gestor.rutas().entorno());
                idioma::texto("modelo_de_fuera", codigo, &[])
            },
            |otro| sigue_encendido(gestor, carga.ident, otro),
        ));
    }
    Decision::Hermanos(
        ajenos
            .into_iter()
            .filter_map(|a| instancia_de(&hermanas, &a.cmd).cloned().map(|h| (h, a)))
            .collect(),
    )
}

/// Cómo acaba pedirle a otra instancia que suelte su modelo ([`pedir_que_suelte`]).
pub(super) enum Peticionada {
    /// Lo soltó: el modelo que dice.
    Suelto(String),
    /// Sigue respondiendo con el modelo que dice.
    Ocupado(Option<String>),
    /// No contesta a tiempo: puede estar respondiendo.
    Tarda,
    /// Su gestor no contesta.
    Nadie,
    /// Contesta que no puede.
    Falla,
}

/// `pedir_que_suelte(nombre, turno)`: le pide a otra instancia que suelte su modelo, sin cortar una respuesta: si está
/// ocupada (409), se le repite mientras le quede plazo a quien pidió `ident`. Una respuesta que no se entiende es de
/// nadie.
pub(super) fn pedir_que_suelte(
    registro: &Registro<'_>,
    hermana: &Hermana,
    ident: &str,
    queda: &mut Duration,
) -> Peticionada {
    let nombre = &hermana.nombre;
    let peticion = Peticion::post("/descargar?si_ocioso=1", Duration::from_secs(40));
    loop {
        let inicio = Instant::now();
        let campo = |cuerpo: &[u8], clave: &str| {
            let datos = serde_json::from_slice::<Value>(cuerpo).ok()?;
            Some(datos.as_object()?.get(clave).cloned().unwrap_or_default())
        };
        match http_local::contestar(hermana.puerto, &peticion) {
            Ok((codigo, cuerpo)) if (200..300).contains(&codigo) => {
                return campo(&cuerpo, "descargado").map_or(Peticionada::Nadie, |soltado| {
                    let soltado = Some(&soltado).filter(|s| json_py::verdadero(Some(s)));
                    Peticionada::Suelto(
                        soltado.map_or_else(|| "?".to_owned(), |s| py::texto_de(Some(s))),
                    )
                });
            }
            Ok((409, cuerpo)) => {
                let ocupado = campo(&cuerpo, "ocupado");
                if queda.is_zero() {
                    let dicho = py::texto_de(ocupado.as_ref());
                    registro.log(&format!(
                        "{nombre} sigue generando con {dicho}; no cargo {ident}"
                    ));
                    let otro = ocupado.as_ref().and_then(Value::as_str);
                    return Peticionada::Ocupado(otro.map(str::to_owned));
                }
            }
            Ok((codigo, _)) => {
                // `str(HTTPError)`; la frase es la canónica del código, la que envían los gestores.
                let razon = ureq::http::StatusCode::from_u16(codigo)
                    .ok()
                    .and_then(|c| c.canonical_reason())
                    .unwrap_or_default();
                registro.log(&format!(
                    "{nombre} no pudo soltar su modelo (HTTP Error {codigo}: {razon})"
                ));
                return Peticionada::Falla;
            }
            Err(SinRespuesta::Tarda) => {
                registro.log(&format!(
                    "el gestor de {nombre} no contesta a tiempo; no cierro su modelo"
                ));
                return Peticionada::Tarda;
            }
            Err(SinRespuesta::Nadie) => return Peticionada::Nadie,
        }
        std::thread::sleep(Duration::from_secs(1));
        *queda = queda.saturating_sub(inicio.elapsed());
    }
}

/// Si otra instancia dejó sitio ([`soltar_hermano`]).
#[derive(Clone)]
pub(super) enum Soltado {
    Si,
    /// Está respondiendo y no se le corta: el motivo.
    Ocupado(String),
    /// No se pudo: el motivo.
    No(String),
}

/// `soltar_hermano(nombre, pid, ident, turno)`: otra instancia tiene un modelo cargado y se le pide que lo suelte. Si
/// está generando, no se le corta la respuesta: se le vuelve a pedir mientras quede plazo. Si su gestor no contesta, su
/// backend es un huérfano de la familia y se para aquí; si solo tarda, no: puede estar respondiendo. En cualquier caso no
/// se sigue hasta que el proceso ha muerto y el wired se ha asentado.
pub(super) fn soltar_hermano(
    gestor: &Gestor,
    (hermana, pid): (&Hermana, u32),
    ident: &str,
    queda: &mut Duration,
) -> Result<Soltado, Fallo> {
    let nombre = &hermana.nombre;
    let base = liberar::wired(&gestor.registro());
    let no_se_apaga = || Ok(Soltado::No(texto_de(gestor, "modelo_no_se_apaga", ident)));
    let soltado = match pedir_que_suelte(&gestor.registro(), hermana, ident, queda) {
        Peticionada::Suelto(soltado) => soltado,
        Peticionada::Ocupado(otro) => {
            let motivo = motivo::ocupado(gestor.rutas(), ident, otro.as_deref());
            return Ok(Soltado::Ocupado(motivo));
        }
        Peticionada::Tarda | Peticionada::Falla => return no_se_apaga(),
        Peticionada::Nadie => {
            gestor.log(&format!(
                "el gestor de {nombre} no responde; paro su backend huérfano (pid {pid})"
            ));
            terminar_proceso(pid, 8)?;
            "?".to_owned()
        }
    };
    let mut muerto = false;
    for _ in 0..160 {
        if !proceso_vivo(pid) {
            muerto = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(250));
    }
    if !muerto {
        gestor.log(&format!(
            "el modelo de {nombre} no se descargó a tiempo; no cargo otro encima"
        ));
        return no_se_apaga();
    }
    gestor.log(&format!(
        "{nombre} soltó {soltado} para cargar {ident} aquí"
    ));
    if let Some(base) = base
        && !super::asegurar::esperar_wired(gestor, base, 45)
    {
        gestor.log(&format!(
            "el modelo de {nombre} no liberó su memoria a tiempo; no arranco otro para no provocar un pico de wired"
        ));
        return no_se_apaga();
    }
    Ok(Soltado::Si)
}

/// `terminar_proceso(pid, espera)`: SIGTERM, un segundo SIGTERM (llama-server lo atiende en el acto)
/// y SIGKILL, esperando a que muera tras cada uno. Un error que no es «no existe» lanza.
fn terminar_proceso(pid: u32, espera: u32) -> Result<(), Fallo> {
    let pid = libc::pid_t::try_from(pid)
        .ok()
        .filter(|p| *p > 0)
        .ok_or(Fallo::NoPortado("un PID fuera de rango"))?;
    for senal in [libc::SIGTERM, libc::SIGTERM, libc::SIGKILL] {
        // SAFETY: `kill` recibe un PID positivo (nunca un grupo) y una señal constante.
        if unsafe { libc::kill(pid, senal) } != 0 {
            let error = std::io::Error::last_os_error();
            if error.raw_os_error() == Some(libc::ESRCH) {
                return Ok(());
            }
            return Err(Fallo::Lanza(format!("OSError: {error}")));
        }
        for _ in 0..espera * 4 {
            if !proceso_vivo(pid.unsigned_abs()) {
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(250));
        }
    }
    Ok(())
}

/// `proceso_vivo(pid)`: recoge al hijo si ya murió (un zombi responde a `kill(pid, 0)`) y si no,
/// `kill(pid, 0)`.
pub(super) fn proceso_vivo(pid: u32) -> bool {
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    if pid <= 0 {
        return false;
    }
    let mut estado = 0;
    // SAFETY: `waitpid` con `WNOHANG` sobre un PID positivo no bloquea; si no es hijo, da ECHILD.
    if unsafe { libc::waitpid(pid, &raw mut estado, libc::WNOHANG) } == pid {
        return false;
    }
    // SAFETY: la señal 0 solo comprueba que el proceso existe; el PID es positivo.
    unsafe { libc::kill(pid, 0) == 0 }
}

#[cfg(test)]
mod pruebas {
    use std::cell::{Cell, RefCell};
    use std::collections::HashMap;

    use serde_json::json;

    use super::super::banco::Banco;
    use super::*;

    fn hermana(nombre: &str, backend: u16) -> Hermana {
        Hermana {
            nombre: nombre.into(),
            puerto: backend - 1,
            backend,
        }
    }

    /// Con menos de 64 GB solo cabe uno: si el que está es de Brida se dice cuál, y si no, que es de fuera.
    #[test]
    fn el_que_estorba_se_llama_por_su_nombre_si_es_de_brida() {
        let servicio = json!({"motor": "llamacpp", "compartido": {"puerto": 7001, "servicio": "ai.prueba.alfa"}});
        let banco = Banco::nuevo(&json!({"alfa": servicio}), Vec::new());
        let carga = Carga {
            ident: "beta",
            pedira: 1.0,
            origen: "medido",
            saliente: None,
        };
        let motivo = |puerto: u16| {
            let vivos = vec![Ajeno {
                pid: 1,
                cmd: format!("llama-server --port {puerto}"),
            }];
            match decidir(
                &banco.gestor,
                &carga,
                vivos,
                (32.0, Techos::de(&serde_json::Map::new())),
            ) {
                Decision::Extrano(motivo) => motivo,
                _ => panic!("no caben los dos"),
            }
        };
        assert!(motivo(7001).starts_with("«beta» no puede entrar ahora: «alfa» sigue encendido"));
        assert!(motivo(7002).contains("fuera de Brida"));
    }

    #[test]
    fn el_backend_propio_y_las_informativas_no_cuentan() {
        assert_eq!(ajeno(7, "llama-server --port 8791 -m x", 8791), None);
        // Por subcadena, como el original: `--port 87910` también es el propio.
        assert_eq!(ajeno(7, "llama-server --port 87910", 8791), None);
        assert_eq!(ajeno(7, "  llama-server --version ", 8791), None);
        assert_eq!(ajeno(7, "llama-server -h", 8791), None);
        assert_eq!(
            ajeno(7, "llama-server --helpme", 8791).map(|a| a.pid),
            Some(7)
        );
        assert_eq!(
            ajeno(7, " /x/llama-server --port 8793\n", 8791),
            Some(Ajeno {
                pid: 7,
                cmd: "/x/llama-server --port 8793".into()
            })
        );
    }

    #[test]
    fn instancia_de_exige_el_puerto_entero() {
        let hermanas = [hermana("omp", 8793), hermana("dsh", 8799)];
        let nombre = |cmd: &str| instancia_de(&hermanas, cmd).map(|h| h.nombre.clone());
        assert_eq!(nombre("llama-server --port 8793"), Some("omp".into()));
        assert_eq!(nombre("llama-server --port 8793 -m x"), Some("omp".into()));
        assert_eq!(nombre("llama-server --port 87930"), None);
        assert_eq!(
            nombre("x --port 87930 llama-server --port 8799\t-c 1"),
            Some("dsh".into())
        );
        assert_eq!(nombre("llama-server --port=8793"), None);
    }

    #[test]
    fn terminar_proceso_para_y_recoge_al_hijo() {
        let mut hijo = std::process::Command::new("/bin/sleep")
            .arg("60")
            .spawn()
            .expect("sleep");
        let pid = hijo.id();
        assert!(proceso_vivo(pid));
        assert!(terminar_proceso(pid, 8).is_ok());
        assert!(!proceso_vivo(pid));
        // Ya no existe: termina sin error.
        assert!(terminar_proceso(pid, 1).is_ok());
        assert!(!proceso_vivo(0));
        // `proceso_vivo` ya lo recogió: `wait` no encuentra al hijo.
        assert!(hijo.wait().is_err());
    }

    /// Un sistema de mentira: la tabla de procesos (PID → padre y ejecutable), las búsquedas de
    /// servidores sucesivas y lo que se pidió.
    struct Falso {
        tabla: HashMap<i64, (i64, String)>,
        rondas: RefCell<Vec<Vec<Ajeno>>>,
        wired: Option<f64>,
        asentado: bool,
        solicitudes: Cell<u32>,
        fallo: Option<String>,
    }

    impl Sistema for Falso {
        fn otros(&self) -> Vec<Ajeno> {
            let mut rondas = self.rondas.borrow_mut();
            if rondas.len() > 1 {
                rondas.remove(0)
            } else {
                rondas.first().cloned().unwrap_or_default()
            }
        }
        fn padre_y_nombre(&self, pid: i64) -> Option<(i64, String)> {
            self.tabla.get(&pid).cloned()
        }
        fn wired(&self) -> Option<f64> {
            self.wired
        }
        fn avisar(&self, aviso: &str) -> Result<(), String> {
            if aviso == AVISO {
                self.solicitudes.set(self.solicitudes.get() + 1);
            }
            self.fallo.clone().map_or(Ok(()), Err)
        }
        fn esperar_wired(&self, _: f64) -> bool {
            self.asentado
        }
    }

    fn motor(pid: u32) -> Ajeno {
        Ajeno {
            pid,
            cmd: "llama-server --port 9".into(),
        }
    }

    const SUPERVISOR: &str = "/Applications/Ejemplo.app/Contents/Resources/supervisor";
    const APLICACION: &str = "/Applications/Ejemplo.app/Contents/MacOS/Ejemplo";
    const AVISO: &str = "com.ejemplo.app.liberar";

    fn declaradas() -> Vec<App> {
        vec![App {
            proceso: SUPERVISOR.to_owned(),
            aviso: AVISO.to_owned(),
        }]
    }

    fn con_la_app() -> Falso {
        let tabla = HashMap::from([
            (50, (40, "/x/llama-server".to_owned())),
            (40, (30, SUPERVISOR.to_owned())),
            (30, (1, APLICACION.to_owned())),
            (60, (2, "/bin/sleep".to_owned())),
            (2, (1, "/bin/zsh".to_owned())),
            (1, (0, "/sbin/launchd".to_owned())),
        ]);
        Falso {
            tabla,
            rondas: RefCell::new(vec![vec![]]),
            wired: Some(30.0),
            asentado: true,
            solicitudes: Cell::new(0),
            fallo: None,
        }
    }

    fn esperar(falso: &Falso, primera: &[Ajeno]) -> Result<Option<String>, Fallo> {
        esperar_apps(falso, &declaradas(), primera, Duration::from_secs(2))
    }

    #[test]
    fn sin_motores_de_la_app_no_se_pide_nada() {
        let falso = con_la_app();
        assert!(matches!(esperar(&falso, &[motor(60)]), Ok(None)));
        assert!(matches!(esperar(&falso, &[]), Ok(None)));
        assert_eq!(falso.solicitudes.get(), 0);
    }

    #[test]
    fn la_app_suelta_su_modelo() {
        let falso = con_la_app();
        *falso.rondas.borrow_mut() = vec![vec![motor(50)], vec![motor(60)]];
        assert!(matches!(esperar(&falso, &[motor(60), motor(50)]), Ok(None)));
        assert_eq!(falso.solicitudes.get(), 1);
    }

    #[test]
    fn la_app_que_no_libera_la_memoria() {
        let mut falso = con_la_app();
        falso.asentado = false;
        let motivo = esperar(&falso, &[motor(50)]).ok().flatten();
        assert_eq!(
            motivo.as_deref(),
            Some("Ejemplo no liberó su memoria a tiempo")
        );
    }

    #[test]
    fn la_app_que_sigue_procesando() {
        let falso = con_la_app();
        *falso.rondas.borrow_mut() = vec![vec![motor(50)]];
        let motivo = esperar_apps(
            &falso,
            &declaradas(),
            &[motor(50)],
            Duration::from_millis(600),
        )
        .ok()
        .flatten();
        assert_eq!(
            motivo.as_deref(),
            Some("Ejemplo sigue procesando; vuelve a intentarlo cuando termine")
        );
    }

    #[test]
    fn sin_medida_del_wired_no_se_pide_nada() {
        let mut falso = con_la_app();
        falso.wired = None;
        let motivo = esperar(&falso, &[motor(50)]).ok().flatten();
        assert_eq!(motivo.as_deref(), Some(liberar::SIN_MEDIDA));
        assert_eq!(falso.solicitudes.get(), 0);
    }

    #[test]
    fn una_solicitud_que_falla_lanza() {
        let mut falso = con_la_app();
        falso.fallo = Some("RuntimeError: x".into());
        assert!(
            matches!(esperar(&falso, &[motor(50)]), Err(Fallo::Lanza(m)) if m == "RuntimeError: x")
        );
    }

    #[test]
    fn solo_cuenta_el_hijo_del_supervisor_de_la_aplicacion() {
        let mut falso = con_la_app();
        let apps = declaradas();
        assert_eq!(app_del_motor(&falso, 50, &apps), apps.first());
        assert_eq!(
            app_del_motor(&falso, 50, &[]),
            None,
            "sin declarar, no se avisa"
        );
        assert_eq!(app_del_motor(&falso, 40, &apps), None);
        assert_eq!(app_del_motor(&falso, 99, &apps), None);
        falso
            .tabla
            .insert(30, (1, "/Applications/Otra.app/x".into()));
        assert_eq!(app_del_motor(&falso, 50, &apps), None);
    }

    /// La ruta del motor detrás de un enlace simbólico. La declarada, literal (la ruta con la
    /// que se lanzó) y la ruta resuelta (la que da libproc) difieren; `misma_ruta` debe
    /// aceptar las dos formas. Con la igualdad simple el caso del enlace falla.
    #[test]
    fn la_ruta_detras_de_un_enlace_se_reconoce() {
        /// Borra la carpeta al salir de la prueba, pase o falle.
        struct Carpeta(std::path::PathBuf);
        impl Drop for Carpeta {
            fn drop(&mut self) {
                std::fs::remove_dir_all(&self.0).ok();
            }
        }
        let base = std::env::temp_dir().join(format!(
            "brida-ajenos-enlace-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .expect("reloj")
                .as_nanos()
        ));
        let _guarda = Carpeta(base.clone());
        let real = base.join("real");
        std::fs::create_dir_all(&real).expect("crear carpeta real");
        let enlace = base.join("enlace");
        std::os::unix::fs::symlink(&real, &enlace).expect("crear enlace simbólico");
        // La «constante» es la ruta literal que pasa por el enlace; la reportada es la resuelta
        // (lo que devuelve `proc_pidpath` para un proceso lanzado por la ruta literal).
        let constante = enlace.join("Ejemplo");
        std::fs::write(&constante, b"x").expect("crear el archivo tras el enlace");
        let reportada =
            std::fs::canonicalize(real.join("Ejemplo")).expect("ruta canónica de la reportada");
        let reportada = reportada.to_str().expect("la ruta canónica es UTF-8");
        let constante = constante.to_str().expect("la constante es UTF-8");
        assert!(
            misma_ruta(reportada, constante),
            "la ruta resuelta debe reconocer la constante tras el enlace"
        );
        // La igualdad literal sigue funcionando (misma cadena, sin enlace de por medio).
        assert!(misma_ruta(reportada, reportada));
        // Una ruta que no es la de la aplicación no casa.
        assert!(!misma_ruta(reportada, "/Applications/Otra.app/x"));
    }
}
