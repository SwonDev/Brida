//! Lectura única de la tabla de procesos (`ps`, `pgrep`, `lsof`) equivalente a
//! `backend/gestor_modelos/tabla_procesos.py`.
//!
//! La línea de órdenes de un proceso puede traer bytes que no son UTF-8 (por ejemplo un Latin-1
//! `0xE1` en `argv`). Aquí las órdenes se leen siempre en bytes sin pasar por shell y con un
//! plazo acotado (`PLAZO_S = 20`):
//! - [`salida_ps_bytes`] conserva cada byte intacto para comparar rutas del sistema operativo.
//! - [`salida_ps`] decodifica con sustitución (`U+FFFD`), equivalente a `decode("utf-8", "replace")`.
//! - [`visible`] convierte bytes potencialmente no UTF-8 en texto apto para mostrar o guardar.

use std::collections::BTreeMap;
use std::io::{self, Read};
use std::os::unix::fs::PermissionsExt as _;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use regex::Regex;

use crate::{Error, RutasBrida, libproc, posix};

/// Ruta absoluta de `lsof` (vive en `/usr/sbin`, que no siempre está en el `PATH`).
pub const RUTA_LSOF: &str = "/usr/sbin/lsof";

/// Ruta de `lsof` para este entorno.
///
/// Solo bajo aislamiento validado (`rutas.aislado()`), `BRIDA_LSOF_PRUEBA` puede apuntar a un
/// ejecutable real contenido en `rutas.nvme_pruebas()` (para las pruebas). Fuera de ese
/// aislamiento, o si la ruta no supera la contención, devuelve siempre [`RUTA_LSOF`].
#[must_use]
pub fn ruta_lsof(rutas: &RutasBrida) -> String {
    if !rutas.aislado() {
        return RUTA_LSOF.to_owned();
    }
    let Some(candidata) = rutas.entorno().var_no_vacia("BRIDA_LSOF_PRUEBA") else {
        return RUTA_LSOF.to_owned();
    };
    let (Ok(base), Ok(real)) = (
        std::fs::canonicalize(rutas.nvme_pruebas()),
        std::fs::canonicalize(candidata),
    ) else {
        return RUTA_LSOF.to_owned();
    };
    let (Some(base_s), Some(real_s)) = (base.to_str(), real.to_str()) else {
        return RUTA_LSOF.to_owned();
    };
    let ejecutable = std::fs::metadata(&real)
        .is_ok_and(|meta| meta.is_file() && (meta.permissions().mode() & 0o111 != 0));
    if ejecutable && posix::cuelga_de(real_s, base_s) == Some(true) {
        return real_s.to_owned();
    }
    RUTA_LSOF.to_owned()
}

/// Plazo por defecto en segundos de cada lectura de la tabla de procesos.
pub const PLAZO_S: u64 = 20;

/// Plazo por defecto como [`Duration`].
pub const PLAZO_DEFECTO: Duration = Duration::from_secs(PLAZO_S);

/// Límite de lectura por flujo (16 MiB) para evitar consumo sin cota.
pub const LIMITE_SALIDA: usize = 16 * 1024 * 1024;

/// Si un código de salida distinto de cero debe devolverse como error (`check=True` en Python).
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ExigirExito {
    /// Acepta cualquier código de salida y devuelve stdout (comportamiento por defecto de `salida_ps`).
    #[default]
    No,
    /// Falla con `Error::Io` si el proceso termina con código distinto de cero o por señal.
    Si,
}

/// Opciones de ejecución para [`salida_ps`] y funciones relacionadas.
#[derive(Debug, Clone)]
pub struct OpcionesPs<'a> {
    /// Tiempo máximo de espera antes de terminar el proceso y devolver `TimedOut`.
    pub plazo: Duration,
    /// Máximo de bytes aceptados por flujo (`stdout` y `stderr`).
    pub limite: usize,
    /// Entorno completo opcional (si es `None`, hereda el del proceso actual).
    pub entorno: Option<&'a BTreeMap<String, String>>,
    /// Si se exige código de salida 0 (`check=True` en Python).
    pub exigir_exito: ExigirExito,
}

impl Default for OpcionesPs<'_> {
    fn default() -> Self {
        Self {
            plazo: PLAZO_DEFECTO,
            limite: LIMITE_SALIDA,
            entorno: None,
            exigir_exito: ExigirExito::No,
        }
    }
}

/// Ejecuta `argumentos` (sin shell, con plazo y límite de salida) y devuelve `stdout` en bytes.
///
/// El plazo se cuenta desde **antes** de lanzar el proceso: si el `spawn` se queda dentro del
/// kernel (el bloqueo de `__posix_spawn`), el plazo manda y devuelve `TimedOut`; el hilo de
/// lanzamiento, ya abandonado, mata y recoge a su hijo cuando por fin devuelva.
///
/// # Errors
///
/// Devuelve [`Error::Io`] si `argumentos` está vacío, si el proceso no arranca, si vence
/// `opciones.plazo` (`io::ErrorKind::TimedOut`), o si `exigir_exito == ExigirExito::Si` y el
/// proceso falla; [`Error::SalidaExcedida`] si algún flujo rebasa `opciones.limite`.
pub fn salida_ps_bytes(argumentos: &[&str], opciones: &OpcionesPs<'_>) -> Result<Vec<u8>, Error> {
    salida_ps_bytes_con(argumentos, opciones, |mut cmd| cmd.spawn())
}

/// Estado que el hilo de lanzamiento deja para el hilo principal.
enum Lanzamiento {
    /// Todavía no se sabe si el proceso arrancó.
    Pendiente,
    /// El proceso arrancó; el hilo principal lo toma para leer su salida.
    Hijo(Child),
    /// El `spawn` falló.
    Error(io::Error),
    /// El plazo venció antes de recibir al hijo; quien lo encuentre limpia al hijo suelto.
    Abandonado,
}

/// [`salida_ps_bytes`] con el lanzador inyectable: las pruebas sustituyen `cmd.spawn()` por un
/// lanzador que tarda más que el plazo y comprueban que el plazo manda y que el hijo abandonado
/// se recoge.
fn salida_ps_bytes_con<F>(
    argumentos: &[&str],
    opciones: &OpcionesPs<'_>,
    lanzar: F,
) -> Result<Vec<u8>, Error>
where
    F: Fn(Command) -> io::Result<Child> + Send + 'static,
{
    let Some((programa, resto)) = argumentos.split_first() else {
        return Err(Error::io(
            "argumentos vacíos en salida_ps",
            io::Error::new(io::ErrorKind::InvalidInput, "falta el ejecutable"),
        ));
    };
    let mut cmd = Command::new(programa);
    cmd.args(resto)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(env) = opciones.entorno {
        cmd.env_clear().envs(env);
    }

    let plazo = opciones.plazo;
    let limite = opciones.limite;
    let inicio = Instant::now();

    // El lanzamiento corre en su propio hilo y el `JoinHandle` se suelta a propósito: si el
    // `spawn` se queda dentro del kernel, el plazo principal vence y este hilo sigue vivo hasta
    // que el kernel devuelva; entonces mata y recoge a su hijo.
    let estado = Arc::new(Mutex::new(Lanzamiento::Pendiente));
    let estado_hilo = Arc::clone(&estado);
    thread::spawn(move || {
        let resultado = lanzar(cmd);
        let mut candado = match estado_hilo.lock() {
            Ok(cerrojo) => cerrojo,
            // El cerrojo no se envenena (nadie libera un pánico bajo él); se recupera por si
            // acaso para no dejar al hijo suelto.
            Err(cerrojo) => cerrojo.into_inner(),
        };
        if matches!(*candado, Lanzamiento::Abandonado) {
            if let Ok(mut hijo) = resultado {
                let _ = hijo.kill();
                let _ = hijo.wait();
            }
        } else {
            *candado = match resultado {
                Ok(hijo) => Lanzamiento::Hijo(hijo),
                Err(causa) => Lanzamiento::Error(causa),
            };
        }
    });

    // Sondea el resultado; el plazo se cuenta desde `inicio`, antes del spawn.
    let mut child = espera_hijo(&estado, programa, plazo, inicio)?;

    let stdout = child.stdout.take().ok_or_else(|| {
        Error::io(
            "Stdio::piped no dejó stdout disponible",
            io::Error::other("stdout ausente"),
        )
    })?;
    let stderr = child.stderr.take().ok_or_else(|| {
        Error::io(
            "Stdio::piped no dejó stderr disponible",
            io::Error::other("stderr ausente"),
        )
    })?;

    let proceso = Arc::new(Mutex::new(Some(child)));
    let excedido = Arc::new(AtomicBool::new(false));
    let vencido = Arc::new(AtomicBool::new(false));
    // La lectura y la espera usan lo que queda del plazo ya transcurrido el spawn.
    let restante = plazo.saturating_sub(inicio.elapsed());

    let (unido_out, unido_err, codigo) = thread::scope(|ambito| {
        let h_out = ambito.spawn(|| leer_acotado(stdout, limite, &excedido, &proceso));
        let h_err = ambito.spawn(|| leer_acotado(stderr, limite, &excedido, &proceso));
        let res_espera = esperar_con_plazo(&proceso, restante, &vencido);
        (h_out.join(), h_err.join(), res_espera)
    });

    let codigo = codigo?;
    if vencido.load(Ordering::Relaxed) {
        return Err(plazo_agotado(programa, plazo));
    }
    let out = desempaquetar_hilo(unido_out, "stdout")?;
    let _err = desempaquetar_hilo(unido_err, "stderr")?;
    if excedido.load(Ordering::Relaxed) {
        return Err(Error::SalidaExcedida { limite });
    }
    if opciones.exigir_exito == ExigirExito::Si && codigo != Some(0) {
        return Err(Error::io(
            format!("{programa} terminó con código {codigo:?}"),
            io::Error::other("proceso fallido"),
        ));
    }
    Ok(out)
}

/// Sondea el resultado del lanzamiento hasta obtener al hijo o vencer el plazo. El plazo se
/// cuenta desde `inicio` (tomado antes del spawn). Devuelve el hijo si llega a tiempo; si vence
/// el plazo, abandona el hilo de lanzamiento (que matará y recogerá al hijo si llega tarde) y
/// devuelve `TimedOut`; si el `spawn` falló, devuelve el error de lanzamiento.
fn espera_hijo(
    estado: &Arc<Mutex<Lanzamiento>>,
    programa: &str,
    plazo: Duration,
    inicio: Instant,
) -> Result<Child, Error> {
    let paso = Duration::from_millis(10);
    let child = loop {
        let tomado = {
            let mut candado = estado.lock().map_err(|_| {
                Error::io(
                    "al bloquear el cerrojo del lanzamiento",
                    io::Error::other("cerrojo envenenado"),
                )
            })?;
            match std::mem::replace(&mut *candado, Lanzamiento::Pendiente) {
                Lanzamiento::Hijo(hijo) => Some(Ok(hijo)),
                Lanzamiento::Error(causa) => Some(Err(causa)),
                // Pendiente (o Abandonado, imposible mientras se sondea): nada que tomar.
                _ => None,
            }
        };
        match tomado {
            Some(Ok(mut hijo)) => {
                if inicio.elapsed() >= plazo {
                    // Llegó justo al vencer el plazo: se mata y se recoge.
                    let _ = hijo.kill();
                    let _ = hijo.wait();
                    return Err(plazo_agotado(programa, plazo));
                }
                break hijo;
            }
            Some(Err(causa)) => return Err(Error::io(format!("al lanzar {programa}"), causa)),
            None => {
                if inicio.elapsed() >= plazo {
                    // Vence el plazo sin hijo: se abandona el hilo. Si el hijo llegara justo
                    // ahora, se mata y se recoge aquí; si llega tarde, lo hace el hilo abandonado.
                    let tarde = {
                        let mut candado = estado.lock().map_err(|_| {
                            Error::io(
                                "al bloquear el cerrojo del lanzamiento",
                                io::Error::other("cerrojo envenenado"),
                            )
                        })?;
                        match std::mem::replace(&mut *candado, Lanzamiento::Abandonado) {
                            Lanzamiento::Hijo(hijo) => Some(hijo),
                            _ => None,
                        }
                    };
                    if let Some(mut hijo) = tarde {
                        let _ = hijo.kill();
                        let _ = hijo.wait();
                    }
                    return Err(plazo_agotado(programa, plazo));
                }
                thread::sleep(paso.min(plazo.saturating_sub(inicio.elapsed())));
            }
        }
    };
    Ok(child)
}

/// El error `TimedOut` cuando vence el plazo de un [`salida_ps_bytes_con`].
fn plazo_agotado(programa: &str, plazo: Duration) -> Error {
    Error::io(
        format!(
            "plazo agotado ({} ms) al ejecutar {programa}",
            plazo.as_millis()
        ),
        io::Error::new(io::ErrorKind::TimedOut, "plazo agotado"),
    )
}

/// Ejecuta `argumentos` y devuelve `stdout` decodificado en UTF-8 con sustitución (`U+FFFD`),
/// equivalente a `tabla_procesos.salida_ps(..., exacta=False)`.
///
/// # Errors
///
/// Los mismos que [`salida_ps_bytes`].
pub fn salida_ps(argumentos: &[&str], opciones: &OpcionesPs<'_>) -> Result<String, Error> {
    let bytes = salida_ps_bytes(argumentos, opciones)?;
    Ok(visible(&bytes))
}

/// Equivale a `tabla_procesos.salida_ps_pid(..., exacta=True)` devolviendo los bytes sin pérdida.
///
/// # Errors
///
/// Devuelve error si `pids` está vacío o si falla la ejecución de `ps`.
pub fn salida_ps_pid_bytes(
    pids: &[u32],
    columnas: &[&str],
    ejecutable: &str,
    opciones_ps: &[&str],
    opciones: &OpcionesPs<'_>,
) -> Result<Vec<u8>, Error> {
    if pids.is_empty() {
        return Err(Error::io(
            "lista de PIDs vacía en salida_ps_pid",
            io::Error::new(io::ErrorKind::InvalidInput, "sin PIDs"),
        ));
    }
    let lista = pids
        .iter()
        .map(u32::to_string)
        .collect::<Vec<_>>()
        .join(",");
    let cols = if columnas.is_empty() {
        vec!["command="]
    } else {
        columnas.to_vec()
    };
    let mut args: Vec<&str> = Vec::with_capacity(3 + opciones_ps.len() + cols.len() * 2);
    args.push(ejecutable);
    args.extend_from_slice(opciones_ps);
    for c in cols {
        args.push("-o");
        args.push(c);
    }
    args.push("-p");
    args.push(&lista);
    salida_ps_bytes(&args, opciones)
}

/// Equivale a `tabla_procesos.salida_ps_pid(..., exacta=False)`.
///
/// # Errors
///
/// Los mismos que [`salida_ps_pid_bytes`].
pub fn salida_ps_pid(
    pids: &[u32],
    columnas: &[&str],
    ejecutable: &str,
    opciones_ps: &[&str],
    opciones: &OpcionesPs<'_>,
) -> Result<String, Error> {
    let bytes = salida_ps_pid_bytes(pids, columnas, ejecutable, opciones_ps, opciones)?;
    Ok(visible(&bytes))
}

/// Filtra los PIDs de una salida `ps -axo pid=,command=` cuyas líneas casan con alguno de
/// `patrones` (expresiones regulares).
///
/// # Errors
///
/// Devuelve [`Error::Configuracion`] si algún patrón no es una expresión regular válida.
pub fn filtrar_pids_de_salida(salida: &str, patrones: &[&str]) -> Result<Vec<String>, Error> {
    let mut compilados = Vec::with_capacity(patrones.len());
    for p in patrones {
        let re = Regex::new(p).map_err(|e| Error::Configuracion {
            mensaje: format!("patrón inválido en pids_de_patrones ({p}): {e}"),
        })?;
        compilados.push(re);
    }
    let mut pids = Vec::new();
    for linea in salida.lines() {
        let recortada = linea.trim_start();
        let Some(pos) = recortada.find(char::is_whitespace) else {
            continue;
        };
        let pid = &recortada[..pos];
        let cmd = recortada[pos..].trim_start();
        if pid.is_empty() || !pid.bytes().all(|b| b.is_ascii_digit()) || cmd.is_empty() {
            continue;
        }
        if compilados.iter().any(|r| r.is_match(cmd)) {
            pids.push(pid.to_owned());
        }
    }
    Ok(pids)
}

/// Equivale a `tabla_procesos.pids_de_patrones`: lee `ps -axo pid=,command=` tolerando bytes no
/// UTF-8 y devuelve los PIDs cuyas líneas casan con alguno de `patrones`.
///
/// # Errors
///
/// Error si algún patrón es una regex inválida.
pub fn pids_de_patrones(
    patrones: &[&str],
    opciones: &OpcionesPs<'_>,
) -> Result<Vec<String>, Error> {
    // Si `ps` no contesta, la misma tabla sale del núcleo: una lista vacía se leería como «no hay ninguno».
    let salida = salida_ps(&["ps", "-axo", "pid=,command="], opciones)
        .unwrap_or_else(|_| libproc::ordenes());
    filtrar_pids_de_salida(&salida, patrones)
}

/// `pgrep -x <nombre>`: los PID de los procesos que se llaman así; del núcleo, si `pgrep` no contesta.
#[must_use]
pub fn pids_de_nombre(nombre: &str, opciones: &OpcionesPs<'_>) -> Vec<String> {
    match salida_ps(&["pgrep", "-x", nombre], opciones) {
        Ok(salida) => salida.split_whitespace().map(str::to_owned).collect(),
        Err(_) => libproc::con_nombre(nombre),
    }
}

/// La línea de órdenes de `pid` (`ps -o command=`); del núcleo, si `ps` no contesta.
#[must_use]
pub fn orden_de(pid: u32, ejecutable: &str, opciones: &OpcionesPs<'_>) -> String {
    salida_ps_pid(&[pid], &["command="], ejecutable, &[], opciones)
        .unwrap_or_else(|_| libproc::orden(pid))
}

/// La ruta del programa de `pid` (`ps -o comm=`); del núcleo, si `ps` no contesta.
#[must_use]
pub fn programa_de(pid: u32, ejecutable: &str, opciones: &OpcionesPs<'_>) -> String {
    salida_ps_pid(&[pid], &["comm="], ejecutable, &[], opciones)
        .unwrap_or_else(|_| libproc::padre_y_ruta(pid).map_or_else(String::new, |(_, ruta)| ruta))
}

/// Texto apto para mostrar o guardar: sustituye secuencias no UTF-8 por `U+FFFD`.
#[must_use]
pub fn visible(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

fn esperar_con_plazo(
    proceso: &Arc<Mutex<Option<Child>>>,
    plazo: Duration,
    vencido: &Arc<AtomicBool>,
) -> Result<Option<i32>, Error> {
    let inicio = Instant::now();
    let paso = Duration::from_millis(10);
    loop {
        let estado = {
            let mut candado = proceso.lock().map_err(|_| {
                Error::io(
                    "al bloquear el cerrojo del proceso",
                    io::Error::other("cerrojo envenenado"),
                )
            })?;
            match candado.as_mut() {
                Some(child) => child
                    .try_wait()
                    .map_err(|causa| Error::io("al comprobar el proceso", causa))?,
                None => return Ok(None),
            }
        };
        if let Some(st) = estado {
            return Ok(st.code());
        }
        if inicio.elapsed() >= plazo {
            vencido.store(true, Ordering::Relaxed);
            let mut candado = proceso.lock().map_err(|_| {
                Error::io(
                    "al bloquear el cerrojo del proceso",
                    io::Error::other("cerrojo envenenado"),
                )
            })?;
            if let Some(child) = candado.as_mut() {
                let _ = child.kill();
                let _ = child.wait();
            }
            return Ok(None);
        }
        thread::sleep(paso.min(plazo.saturating_sub(inicio.elapsed())));
    }
}

fn leer_acotado(
    mut flujo: impl Read,
    limite: usize,
    excedido: &Arc<AtomicBool>,
    proceso: &Arc<Mutex<Option<Child>>>,
) -> Result<Vec<u8>, Error> {
    let mut contenido = Vec::new();
    let mut trozo = [0u8; 8192];
    loop {
        let leidos = loop {
            match flujo.read(&mut trozo) {
                Ok(n) => break n,
                Err(c) if c.kind() == io::ErrorKind::Interrupted => {}
                Err(c) => return Err(Error::io("al leer la salida del proceso", c)),
            }
        };
        if leidos == 0 {
            return Ok(contenido);
        }
        if leidos > limite.saturating_sub(contenido.len()) {
            excedido.store(true, Ordering::Relaxed);
            if let Ok(mut candado) = proceso.lock()
                && let Some(child) = candado.as_mut()
            {
                let _ = child.kill();
            }
            return Err(Error::SalidaExcedida { limite });
        }
        contenido.extend_from_slice(&trozo[..leidos]);
    }
}

fn desempaquetar_hilo<T>(
    unido: Result<Result<Vec<u8>, Error>, T>,
    flujo: &str,
) -> Result<Vec<u8>, Error> {
    match unido {
        Ok(res) => res,
        Err(_) => Err(Error::io(
            format!("el hilo lector de {flujo} panicó"),
            io::Error::other("pánico en hilo lector"),
        )),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// ¿Vive el proceso? (`kill(pid, 0)`). Solo para PIDs propios que acaba de crear esta
    /// prueba; el `as` se evita con `try_from`.
    fn pid_existe(pid: u32) -> bool {
        let pid = libc::pid_t::try_from(pid).expect("el PID de la prueba cabe en pid_t");
        // SAFETY: `pid` es el propio proceso que lanzó la prueba; `kill(pid, 0)` solo comprueba
        // existencia y permisos: no envía señal ni toca el proceso.
        unsafe { libc::kill(pid, 0) == 0 }
    }

    /// Guarda que mata con `SIGKILL` al hijo que la prueba lanzó, al salir de ella si aún lleva
    /// un PID armado. Se arma en cuanto se recibe el PID del lanzador tardano (antes de las
    /// aserciones) y se desarma cuando se confirma que el hijo desapareció de la tabla, para no
    /// tocar un PID que el sistema pudiera haber reutilizado entre medias.
    struct Matar(Option<u32>);

    impl Matar {
        /// Deja de matar: el hijo ya está muerto y recogido.
        fn desarmar(&mut self) {
            self.0 = None;
        }
    }

    impl Drop for Matar {
        fn drop(&mut self) {
            let Some(pid) = self.0 else {
                return;
            };
            let Ok(pid) = libc::pid_t::try_from(pid) else {
                return;
            };
            // SAFETY: `pid` es el hijo que lanzó el lanzador tardano de esta prueba; si la guarda
            // sigue armada al salir, la prueba está fallando y este `kill` lo cierra para no
            // dejar residuos. Si el PID ya murió, el `kill` devuelve error y se ignora.
            let _ = unsafe { libc::kill(pid, libc::SIGKILL) };
        }
    }

    #[test]
    fn salida_ps_conserva_bytes_y_reemplaza_no_utf8() {
        let opts = OpcionesPs::default();
        let bytes = salida_ps_bytes(&["/usr/bin/printf", "hola\\341fin"], &opts).unwrap();
        assert_eq!(bytes, b"hola\xe1fin");
        assert_eq!(visible(&bytes), "hola\u{FFFD}fin");

        let texto = salida_ps(&["/usr/bin/printf", "hola\\341fin"], &opts).unwrap();
        assert_eq!(texto, "hola\u{FFFD}fin");
    }

    #[test]
    fn salida_ps_respeta_plazo_y_exigir_exito() {
        let opts_corto = OpcionesPs {
            plazo: Duration::from_millis(60),
            ..OpcionesPs::default()
        };
        let err = salida_ps(&["/bin/sleep", "2"], &opts_corto).unwrap_err();
        assert!(matches!(
            err,
            Error::Io { ref causa, .. } if causa.kind() == io::ErrorKind::TimedOut
        ));

        let opts_estricto = OpcionesPs {
            exigir_exito: ExigirExito::Si,
            ..OpcionesPs::default()
        };
        assert!(salida_ps(&["/usr/bin/false"], &opts_estricto).is_err());
        assert_eq!(
            salida_ps(&["/usr/bin/false"], &OpcionesPs::default()).unwrap(),
            ""
        );
    }

    #[test]
    fn el_plazo_manda_sobre_un_spawn_tardano_y_recoge_al_hijo() {
        // Un lanzador falso que tarda 3× el plazo en «arrancar» un hijo real: el plazo principal
        // debe vencer primero (`TimedOut`) y el hilo abandonado debe matar y recoger al hijo.
        let plazo = Duration::from_millis(200);
        let opts = OpcionesPs {
            plazo,
            ..OpcionesPs::default()
        };
        let (aviso, recepcion) = std::sync::mpsc::channel::<u32>();
        let tardano = move |_cmd: Command| -> io::Result<Child> {
            std::thread::sleep(plazo * 3);
            let hijo = Command::new("/bin/sleep")
                .arg("60")
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()?;
            let _ = aviso.send(hijo.id());
            Ok(hijo)
        };
        let inicio = Instant::now();
        let err = salida_ps_bytes_con(&["/bin/ps"], &opts, tardano).unwrap_err();
        let transcurrido = inicio.elapsed();
        // El PID se recibe antes de las aserciones y queda bajo guarda: si una aserción
        // falla, el hijo no sobrevive a la prueba.
        let pid = recepcion
            .recv_timeout(plazo * 4)
            .expect("el lanzador tardano suelta el PID");
        let mut matar = Matar(Some(pid));
        assert!(
            matches!(err, Error::Io { ref causa, .. } if causa.kind() == io::ErrorKind::TimedOut),
            "se esperaba TimedOut: {err:?}"
        );
        assert!(
            transcurrido < plazo * 2,
            "el plazo no mandó sobre el spawn tardano: {transcurrido:?}"
        );
        // El lanzador tardano soltó el PID; luego se sondea hasta que el hijo desaparece de la
        // tabla (ni vivo ni zombi): `kill(pid, 0)` vuelve «no existe».
        let limite = Instant::now() + plazo * 4;
        while pid_existe(pid) && Instant::now() < limite {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(
            !pid_existe(pid),
            "el hilo abandonado no recogió al hijo (pid {pid})"
        );
        // El hijo está muerto y recogido: la guarda ya no tiene nada que matar.
        matar.desarmar();
    }

    #[test]
    fn el_error_de_spawn_se_mapea_igual() {
        let opts = OpcionesPs::default();
        let err = salida_ps_bytes_con(&["/bin/no-existe"], &opts, |_| {
            Err(io::Error::new(
                io::ErrorKind::NotFound,
                "ejecutable inexistente",
            ))
        })
        .unwrap_err();
        match err {
            Error::Io { contexto, .. } => {
                assert!(
                    contexto.contains("al lanzar /bin/no-existe"),
                    "contexto inesperado: {contexto}"
                );
            }
            otro => panic!("se esperaba Error::Io: {otro:?}"),
        }
    }

    #[test]
    fn filtrar_pids_de_salida_ignora_basura_y_soporta_reemplazo() {
        let texto = "  123 /usr/local/bin/llama-server --port 8080\n\
                     456 /ruta/\u{FFFD}/otro\n\
                     abc no-es-pid\n\
                     789 /opt/mlx_lm.server\n";
        let pids = filtrar_pids_de_salida(texto, &["llama-server", "mlx_lm\\.server"]).unwrap();
        assert_eq!(pids, vec!["123", "789"]);
    }

    #[derive(Clone, Copy)]
    enum Aislamiento {
        Si,
        No,
    }

    fn rutas_con_lsof(
        tmp: &std::path::Path,
        aislamiento: Aislamiento,
        valor: Option<&str>,
    ) -> RutasBrida {
        let base = crate::apoyo_pruebas::rutas_prueba(tmp);
        let mut vars = base.entorno().variables().clone();
        if matches!(aislamiento, Aislamiento::No) {
            vars.remove("GESTOR_PRUEBA");
            vars.remove("GESTOR_PRUEBA_RAIZ");
        }
        if let Some(v) = valor {
            vars.insert("BRIDA_LSOF_PRUEBA".to_owned(), v.to_owned());
        } else {
            vars.remove("BRIDA_LSOF_PRUEBA");
        }
        let home = vars.get("HOME").cloned().unwrap_or_default();
        RutasBrida::resolver(&crate::Entorno::nuevo(vars, home)).expect("rutas de la prueba")
    }

    #[test]
    fn ruta_lsof_solo_permite_ejecutable_contenido_en_aislamiento() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("ruta-lsof");
        let base = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let shim = std::path::Path::new(base.nvme_pruebas()).join("shim-lsof");
        std::fs::write(&shim, b"#!/bin/sh\nexit 0\n").expect("escribe shim");
        std::fs::set_permissions(&shim, std::fs::Permissions::from_mode(0o755))
            .expect("hace ejecutable shim");
        let shim_s = shim.to_string_lossy().into_owned();
        let shim_real = std::fs::canonicalize(&shim)
            .expect("canonicaliza shim")
            .to_string_lossy()
            .into_owned();

        assert_eq!(
            ruta_lsof(&rutas_con_lsof(&tmp.ruta, Aislamiento::Si, None)),
            RUTA_LSOF,
            "sin BRIDA_LSOF_PRUEBA debe devolver la constante absoluta"
        );
        assert_eq!(
            ruta_lsof(&rutas_con_lsof(&tmp.ruta, Aislamiento::Si, Some(&shim_s))),
            shim_real,
            "bajo aislamiento validado debe aceptar un ejecutable contenido en nvme_pruebas"
        );
        assert_eq!(
            ruta_lsof(&rutas_con_lsof(&tmp.ruta, Aislamiento::No, Some(&shim_s))),
            RUTA_LSOF,
            "fuera del aislamiento validado debe ignorar BRIDA_LSOF_PRUEBA"
        );
        assert_eq!(
            ruta_lsof(&rutas_con_lsof(
                &tmp.ruta,
                Aislamiento::Si,
                Some("/bin/echo")
            )),
            RUTA_LSOF,
            "un ejecutable fuera de nvme_pruebas debe rechazarse"
        );

        let no_ejec = std::path::Path::new(base.nvme_pruebas()).join("no-ejec");
        std::fs::write(&no_ejec, b"texto").expect("escribe archivo");
        std::fs::set_permissions(&no_ejec, std::fs::Permissions::from_mode(0o644))
            .expect("quita bit de ejecucion");
        assert_eq!(
            ruta_lsof(&rutas_con_lsof(
                &tmp.ruta,
                Aislamiento::Si,
                Some(&no_ejec.to_string_lossy())
            )),
            RUTA_LSOF,
            "un archivo no ejecutable debe rechazarse"
        );

        let enlace = std::path::Path::new(base.nvme_pruebas()).join("enlace-fuera");
        std::os::unix::fs::symlink("/bin/echo", &enlace).expect("crea enlace");
        assert_eq!(
            ruta_lsof(&rutas_con_lsof(
                &tmp.ruta,
                Aislamiento::Si,
                Some(&enlace.to_string_lossy())
            )),
            RUTA_LSOF,
            "un enlace que escape de nvme_pruebas debe rechazarse"
        );
    }
}
