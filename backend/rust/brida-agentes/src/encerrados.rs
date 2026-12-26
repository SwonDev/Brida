//! Quién sigue vivo dentro del recinto de una tarea, aunque haya soltado a su padre, su grupo y su sesión.
//!
//! El recinto se hereda siempre y no se puede dejar, así que basta con preguntar a macOS qué procesos encerrados pueden
//! escribir en la copia y en la casa de la tarea. Solo en la copia no basta: también puede un editor de la App Store con esa
//! carpeta abierta, o el git de Brida.

use std::collections::{HashMap, HashSet};
use std::ffi::{CString, c_char, c_int};
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;
use std::thread;
use std::time::{Duration, Instant};

use crate::pulso::marca;

/// `SANDBOX_FILTER_PATH` de `<sandbox.h>`: la pregunta lleva una ruta.
const FILTRO_RUTA: c_int = 1;
/// Lo que se espera a que cierren por las buenas.
const CORTESIA: Duration = Duration::from_secs(2);

/// Las veces que se le pregunta lo mismo a un proceso antes de mandarle una señal.
const RONDAS: usize = 3;
/// Las miradas seguidas sin ver a nadie que hacen falta para dar un recinto por vacío, y lo que pasa entre dos.
const VECES_VACIO: usize = 16;
const ENTRE_MIRADAS: Duration = Duration::from_millis(2);
/// Las miradas seguidas en las que un proceso no es suyo para no volver a preguntarle.
const FIJO: u8 = 3;
/// Lo que se recuerda quién es ajeno.
const MEMORIA: Duration = Duration::from_secs(5);
/// Lo que se sigue mirando cuando parece que hay alguien.
const DUDA: Duration = Duration::from_secs(2);
/// Lo que se da a uno de dentro para acabar de irse.
const MARGEN: Duration = Duration::from_millis(100);

unsafe extern "C" {
    /// Sin apuntar la pregunta en el registro del sistema.
    static SANDBOX_CHECK_NO_REPORT: c_int;
    /// 0 si el recinto de `pid` lo permite o si no tiene recinto; con `operacion` nula, si tiene recinto. De un proceso que no está,
    /// distinto de 0.
    fn sandbox_check(pid: libc::pid_t, operacion: *const c_char, filtro: c_int, ...) -> c_int;
}

/// Un recinto, por lo que deja escribir: en la copia y en la casa sí, y en la carpeta que contiene la copia no.
struct Recinto {
    dentro: [CString; 2],
    fuera: CString,
    /// Los que no son suyos, con las miradas que llevan sin serlo. Repasar todo el Mac tarda más de lo que vive un proceso que se
    /// releva a sí mismo; mirando solo lo nuevo, siempre se ve al que esté.
    ajenos: HashMap<libc::pid_t, u8>,
    olvidar: Instant,
}

impl Recinto {
    fn de(arbol: &Path, casa: &Path) -> Option<Self> {
        let cadena = |ruta: &Path| CString::new(ruta.as_os_str().as_bytes()).ok();
        Some(Self {
            dentro: [cadena(arbol)?, cadena(casa)?],
            fuera: cadena(arbol.parent()?)?,
            ajenos: HashMap::new(),
            olvidar: Instant::now() + MEMORIA,
        })
    }

    /// Mira una vez y da a `con` los que son suyos con certeza, según los encuentra. Devuelve si parece que hay alguno: puede ser uno
    /// ajeno que nace o que muere, que contesta como si estuviera encerrado.
    ///
    /// Quien desaparece antes de contestar no cuenta, porque en un Mac con trabajo siempre hay alguno. Por eso una mirada sin ver a
    /// nadie no basta, y se pregunta lo primero a los nuevos.
    fn mirar(&mut self, mut con: impl FnMut(libc::pid_t)) -> bool {
        if Instant::now() >= self.olvidar {
            self.ajenos.clear();
            self.olvidar = Instant::now() + MEMORIA;
        }
        let pids = todos();
        let mut alguno = false;
        for &pid in pids.iter().filter(|&&pid| pid > 0) {
            if self.ajenos.get(&pid).is_some_and(|&veces| veces >= FIJO) {
                continue;
            }
            if self.parece(pid) {
                alguno = true;
                self.ajenos.remove(&pid);
                if self.seguro(pid) {
                    con(pid);
                }
            } else {
                // Al nacer contesta que no a todo, pero eso dura un instante y no varias miradas seguidas.
                *self.ajenos.entry(pid).or_default() += 1;
            }
        }
        // El PID de uno que ya no está puede pasar a ser de otro.
        let siguen: HashSet<libc::pid_t> = pids.into_iter().collect();
        self.ajenos.retain(|pid, _| siguen.contains(pid));
        alguno
    }

    fn parece(&self, pid: libc::pid_t) -> bool {
        encerrado(pid) && self.escribe_dentro(pid) && !escribe(pid, &self.fuera)
    }

    fn escribe_dentro(&self, pid: libc::pid_t) -> bool {
        self.dentro.iter().all(|ruta| escribe(pid, ruta))
    }

    /// Suyo con certeza. Un «no puede» también lo contesta quien está naciendo o muriendo, pero un «sí puede» no: cada negativa va
    /// entre dos respuestas buenas, varias veces, y tiene que ser siempre el mismo proceso.
    fn seguro(&self, pid: libc::pid_t) -> bool {
        let Some(nacio) = quien(pid) else {
            return false;
        };
        let puede = || self.escribe_dentro(pid);
        (0..RONDAS)
            .all(|_| puede() && encerrado(pid) && puede() && !escribe(pid, &self.fuera) && puede())
            && quien(pid) == Some(nacio)
    }

    /// Si no se ve a nadie en varias miradas seguidas antes de `limite`. A los que vea, `con`.
    fn vacio(&mut self, limite: Instant, mut con: impl FnMut(libc::pid_t)) -> bool {
        let mut seguidas = 0;
        loop {
            if self.mirar(&mut con) {
                seguidas = 0;
                if Instant::now() >= limite {
                    return false;
                }
            } else {
                seguidas += 1;
                if seguidas == VECES_VACIO {
                    return true;
                }
            }
            thread::sleep(ENTRE_MIRADAS);
        }
    }
}

/// Los procesos del recinto que escribe en `arbol` y en `casa`, que tienen que existir. Solo los que lo son con certeza: a estos se les pueden
/// mandar señales. Para saber si no queda nadie, [`vacio`].
pub fn de(arbol: &Path, casa: &Path) -> Vec<libc::pid_t> {
    let mut suyos = Vec::new();
    if let Some(mut recinto) = Recinto::de(arbol, casa) {
        recinto.mirar(|pid| suyos.push(pid));
    }
    suyos
}

/// Si no queda nadie dentro. Ante la duda, queda alguien.
#[must_use]
pub fn vacio(arbol: &Path, casa: &Path) -> bool {
    let Some(mut recinto) = Recinto::de(arbol, casa) else {
        return false;
    };
    let mut dentro = Vec::new();
    recinto.mirar(|pid| dentro.push(pid));
    if !dentro.is_empty() {
        // El que se está yendo tarda menos que esto.
        thread::sleep(MARGEN);
        if dentro.into_iter().any(|pid| recinto.seguro(pid)) {
            return false;
        }
    }
    recinto.vacio(Instant::now() + DUDA, |_| ())
}

/// Manda `senal` a todo lo que hay en el recinto.
pub fn avisar(arbol: &Path, casa: &Path, senal: c_int) {
    for pid in de(arbol, casa) {
        senalar(pid, senal);
    }
}

/// Cierra todo lo que quede en el recinto y no vuelve hasta que no queda nadie: mientras quede uno, la copia no es de nadie más.
pub fn cerrar(arbol: &Path, casa: &Path) {
    let Some(mut recinto) = Recinto::de(arbol, casa) else {
        return;
    };
    recinto.mirar(|pid| senalar(pid, libc::SIGTERM));
    if recinto.vacio(Instant::now() + CORTESIA, |_| ()) {
        return;
    }
    while !recinto.vacio(Instant::now() + MEMORIA, |pid| senalar(pid, libc::SIGKILL)) {}
}

fn senalar(pid: libc::pid_t, senal: c_int) {
    // SAFETY: `kill` no toma punteros; el PID es positivo y acaba de verse en el recinto.
    unsafe { libc::kill(pid, senal) };
}

/// La marca de inicio del proceso; nada si ya no está.
fn quien(pid: libc::pid_t) -> Option<u64> {
    u32::try_from(pid).ok().and_then(marca)
}

fn encerrado(pid: libc::pid_t) -> bool {
    // SAFETY: con la operación nula y sin filtro no se lee ningún argumento más.
    unsafe { sandbox_check(pid, std::ptr::null(), 0) == 1 }
}

fn escribe(pid: libc::pid_t, ruta: &CString) -> bool {
    // SAFETY: es una constante del sistema.
    let filtro = FILTRO_RUTA | unsafe { SANDBOX_CHECK_NO_REPORT };
    // SAFETY: la operación y la ruta son cadenas de C vivas, y el filtro anuncia que detrás va una ruta.
    unsafe { sandbox_check(pid, c"file-write-data".as_ptr(), filtro, ruta.as_ptr()) == 0 }
}

/// Todos los procesos del Mac.
pub(crate) fn todos() -> Vec<libc::pid_t> {
    // SAFETY: con un búfer nulo solo dice cuántos hay.
    let cuantos = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
    // Con sitio para los que nazcan entre las dos llamadas.
    let mut pids: Vec<libc::pid_t> = vec![0; usize::try_from(cuantos).unwrap_or(0) + 256];
    let largo = c_int::try_from(size_of_val(pids.as_slice())).unwrap_or(0);
    // SAFETY: el búfer es de `pids` y `largo` es su tamaño en bytes.
    let leidos = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), largo) };
    pids.truncate(usize::try_from(leidos).unwrap_or(0));
    pids
}
