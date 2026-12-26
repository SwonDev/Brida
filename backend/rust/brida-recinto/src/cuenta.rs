//! Lo que hace una tarea, contado por quien la cuida: lo que pide al modelo, lo que gastan sus procesos y si está quieta.
//!
//! Lo que escribe en el terminal no cuenta como actividad: un programa atascado sigue moviendo su indicador de espera.

use std::io::{self, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use brida_agentes::encerrados;
use brida_agentes::familia::Familia;
use brida_agentes::pulso::{Pulso, Salida, hoy, marca};
use brida_agentes::senales::{EnQue, Senales};
use brida_agentes::tareas::SUELTA_S;

use crate::despierto::Despierto;

/// Cada cuánto se miran sus procesos.
const MIRADA: Duration = Duration::from_secs(5);
/// Las miradas entre dos escrituras, si no ha pedido nada al modelo.
const ESCRIBIR_CADA: u32 = 3;
/// Lo que tienen que usar sus procesos en una mirada para que cuente: un veinteavo de un núcleo. Una pantalla quieta usa menos.
const TRABAJA_NS: u64 = 250_000_000;
/// Lo que puede tardar de más una mirada con el Mac muy cargado. Si pasa de aquí, ha estado dormido.
const RETRASO_S: u64 = 60;
/// Lo que se conserva del final de una respuesta, donde el modelo dice cuánto ha gastado.
const FINAL: usize = 8 * 1024;
/// Letras por token, tirando por lo bajo (`CARACTERES_POR_TOKEN` del gestor).
const LETRAS_POR_TOKEN: u64 = 3;

/// Lo que ha pedido al modelo. Lo apunta el paso y lo lee el pulso.
#[derive(Debug, Default)]
pub(crate) struct Cuenta {
    peticiones: AtomicU64,
    /// Las que aún no han acabado.
    en_curso: AtomicU64,
    contexto: AtomicU64,
    escritos: AtomicU64,
    ultima_peticion: AtomicU64,
    /// La última vez que el modelo mandó algo.
    recibido: AtomicU64,
}

impl Cuenta {
    /// Empieza una petición con un cuerpo de `largo` bytes, que acaba al soltar lo que devuelve. Hasta que conteste, su tamaño se
    /// estima.
    pub(crate) fn pide(&self, largo: u64) -> EnCurso<'_> {
        self.en_curso.fetch_add(1, Ordering::Relaxed);
        self.peticiones.fetch_add(1, Ordering::Relaxed);
        self.contexto
            .store(largo / LETRAS_POR_TOKEN, Ordering::Relaxed);
        self.ultima_peticion.store(ahora(), Ordering::Relaxed);
        EnCurso(self)
    }

    /// Las que lleva hechas.
    #[cfg(test)]
    pub(crate) fn pedidas(&self) -> u64 {
        self.peticiones.load(Ordering::Relaxed)
    }

    /// Una salida que apunta que el modelo sigue mandando y, al acabar, lo que dice haber gastado.
    pub(crate) fn escuchar<W: Write>(&self, salida: W) -> Escucha<'_, W> {
        Escucha {
            cuenta: self,
            salida,
            cola: Vec::with_capacity(2 * FINAL),
        }
    }
}

/// Una petición que no ha acabado.
#[must_use]
pub(crate) struct EnCurso<'a>(&'a Cuenta);

impl Drop for EnCurso<'_> {
    fn drop(&mut self) {
        self.0.en_curso.fetch_sub(1, Ordering::Relaxed);
    }
}

/// Pasa lo que recibe y se queda con el final.
pub(crate) struct Escucha<'a, W> {
    cuenta: &'a Cuenta,
    salida: W,
    cola: Vec<u8>,
}

impl<W: Write> Write for Escucha<'_, W> {
    fn write(&mut self, datos: &[u8]) -> io::Result<usize> {
        let n = self.salida.write(datos)?;
        self.cuenta.recibido.store(ahora(), Ordering::Relaxed);
        self.cola.extend_from_slice(&datos[..n]);
        if self.cola.len() > 2 * FINAL {
            self.cola.drain(..self.cola.len() - FINAL);
        }
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.salida.flush()
    }
}

impl<W> Drop for Escucha<'_, W> {
    fn drop(&mut self) {
        let texto = String::from_utf8_lossy(&self.cola);
        let escritos = ultimo_numero(&texto, "completion_tokens")
            .or_else(|| ultimo_numero(&texto, "output_tokens"));
        let leidos = ultimo_numero(&texto, "prompt_tokens")
            .or_else(|| ultimo_numero(&texto, "input_tokens"));
        let escritos = escritos.unwrap_or(0);
        self.cuenta.escritos.fetch_add(escritos, Ordering::Relaxed);
        if let Some(leidos) = leidos {
            self.cuenta
                .contexto
                .store(leidos + escritos, Ordering::Relaxed);
        }
    }
}

/// El último valor de `"clave": número`. Dentro de un texto en JSON las comillas van escapadas, así que no se confunde.
fn ultimo_numero(texto: &str, clave: &str) -> Option<u64> {
    let resto = texto.rsplit_once(&format!("\"{clave}\""))?.1;
    let cifras = resto.trim_start().strip_prefix(':')?.trim_start();
    let fin = cifras
        .find(|c: char| !c.is_ascii_digit())
        .unwrap_or(cifras.len());
    cifras[..fin].parse().ok()
}

/// Cómo se sabe qué procesos son de la tarea.
#[derive(Debug)]
pub(crate) enum Dentro {
    /// Los de su recinto: el que escribe en su copia y en su casa.
    Recinto(PathBuf, PathBuf),
    /// Los que ha ido lanzando su programa. Lo que hace no pasa por Brida: lo cuentan sus avisos.
    Familia(Familia),
}

/// Escribe el pulso mientras viva la tarea.
#[derive(Debug)]
pub(crate) struct Vigia {
    copia: PathBuf,
    dentro: Dentro,
    /// El socket con el que el gestor sabe que alguien usa su modelo.
    gestor: Option<PathBuf>,
    cuenta: Arc<Cuenta>,
    pulso: Pulso,
    procesador_ns: u64,
}

impl Vigia {
    pub(crate) fn nuevo(
        copia: PathBuf,
        dentro: Dentro,
        gestor: Option<PathBuf>,
        cuenta: Arc<Cuenta>,
    ) -> Self {
        let antes = Pulso::leer(&copia).unwrap_or_default();
        let (ahora, pid) = (ahora(), std::process::id());
        cuenta.peticiones.store(antes.peticiones, Ordering::Relaxed);
        cuenta.escritos.store(antes.escritos, Ordering::Relaxed);
        cuenta.contexto.store(antes.contexto, Ordering::Relaxed);
        let mut diario = antes.diario.clone();
        diario.abrir(antes.gasto(ahora), &hoy());
        let pulso = Pulso {
            diario,
            pid,
            nacio: marca(pid).unwrap_or(0),
            abierto: ahora,
            antes_s: antes.trabajado_s(ahora),
            ultima_actividad: ahora,
            memoria_gib: 0.0,
            salida: None,
            ..antes
        };
        Self {
            copia,
            dentro,
            gestor,
            cuenta,
            pulso,
            procesador_ns: 0,
        }
    }

    /// Que no se pueda escribir el pulso no para la tarea: solo se sabrá menos de ella.
    pub(crate) fn escribir(&self) {
        let _ = self.pulso.escribir(&self.copia);
    }

    /// Mira cada poco, en otro hilo, hasta que acabe este proceso.
    pub(crate) fn mirar(mut self) {
        thread::spawn(move || {
            let mut sesion = None;
            let mut despierto = Despierto::pedir();
            let mut vuelta = 0_u32;
            loop {
                vuelta = vuelta.wrapping_add(1);
                let hora = ahora();
                // Esta espera no avanza con el Mac dormido, y la hora sí.
                thread::sleep(MIRADA);
                let ha_dormido = despertar(&mut self.pulso, ahora().saturating_sub(hora));
                let antes = (self.pulso.peticiones, self.pulso.pidiendo);
                self.pulsar();
                self.reservar(&mut sesion);
                if !self.trabaja() {
                    despierto = None;
                } else if despierto.is_none() {
                    despierto = Despierto::pedir();
                }
                if vuelta.is_multiple_of(ESCRIBIR_CADA)
                    || antes != (self.pulso.peticiones, self.pulso.pidiendo)
                    || ha_dormido
                {
                    self.escribir();
                }
            }
        });
    }

    /// Espera al modelo o ha hecho algo hace poco. Parada, o a la espera de la persona, deja que el Mac se duerma.
    fn trabaja(&self) -> bool {
        self.pulso.pidiendo || ahora().saturating_sub(self.pulso.ultima_actividad) < SUELTA_S
    }

    fn pulsar(&mut self) {
        // Con lo que se sabía antes de esta mirada: lo que se sume ahora ya es de hoy.
        let llevaba = self.pulso.gasto(ahora());
        self.pulso.diario.abrir(llevaba, &hoy());
        let (mut memoria, mut procesador) = (0_u64, 0_u64);
        let suyos = match &mut self.dentro {
            Dentro::Recinto(arbol, casa) => encerrados::de(arbol, casa),
            Dentro::Familia(familia) => {
                let antes = familia.clone();
                let suyos = familia.mirar();
                if *familia != antes {
                    familia.apuntar(&self.copia);
                }
                suyos
            }
        };
        for pid in suyos {
            if let Some(gasto) = gasto(pid) {
                memoria += gasto.ri_phys_footprint;
                procesador += gasto.ri_user_time + gasto.ri_system_time;
            }
        }
        let ahora = ahora();
        // Al acabar un proceso, lo que usó sale de la suma: solo cuenta lo que crece.
        if procesador.saturating_sub(self.procesador_ns) >= TRABAJA_NS {
            self.pulso.ultima_actividad = ahora;
        }
        self.procesador_ns = procesador;
        match self.dentro {
            Dentro::Recinto(..) => self.apuntar_modelo(),
            Dentro::Familia(_) => {
                self.pulso.pidiendo = de_los_avisos(&mut self.pulso, &self.copia);
            }
        }
        self.pulso.memoria_gib = gib(memoria);
        self.pulso.pico_gib = self.pulso.pico_gib.max(self.pulso.memoria_gib);
    }

    fn apuntar_modelo(&mut self) {
        let de = |cual: &AtomicU64| cual.load(Ordering::Relaxed);
        self.pulso.peticiones = de(&self.cuenta.peticiones);
        self.pulso.pidiendo = de(&self.cuenta.en_curso) > 0;
        self.pulso.contexto = de(&self.cuenta.contexto);
        self.pulso.escritos = de(&self.cuenta.escritos);
        self.pulso.ultima_peticion = self
            .pulso
            .ultima_peticion
            .max(de(&self.cuenta.ultima_peticion));
        self.pulso.ultima_actividad = self
            .pulso
            .ultima_actividad
            .max(self.pulso.ultima_peticion)
            .max(de(&self.cuenta.recibido));
    }

    /// El gestor apaga un modelo a los 30 segundos de que no lo use nadie, y compilar entre dos peticiones tarda más. Mientras
    /// trabaja, la tarea mantiene abierta una sesión con él, como los programas que se abren en un terminal.
    fn reservar(&self, sesion: &mut Option<UnixStream>) {
        let trabaja = ahora().saturating_sub(self.pulso.ultima_peticion) < SUELTA_S;
        if !trabaja {
            *sesion = None;
        } else if sesion.is_none() {
            *sesion = self
                .gestor
                .as_ref()
                .and_then(|socket| UnixStream::connect(socket).ok());
        }
    }

    /// Lo último que se sabe de ella.
    pub(crate) fn acabar(copia: &std::path::Path, cuenta: Option<&Cuenta>, codigo: u8) {
        let Some(mut pulso) = Pulso::leer(copia) else {
            return;
        };
        if let Some(cuenta) = cuenta {
            pulso.peticiones = cuenta.peticiones.load(Ordering::Relaxed);
            pulso.escritos = cuenta.escritos.load(Ordering::Relaxed);
            pulso.contexto = cuenta.contexto.load(Ordering::Relaxed);
        } else {
            de_los_avisos(&mut pulso, copia);
        }
        pulso.pidiendo = false;
        pulso.memoria_gib = 0.0;
        pulso.salida = Some(Salida {
            codigo,
            cuando: ahora(),
        });
        let _ = pulso.escribir(copia);
    }
}

/// Lo que cuentan los avisos de un programa que habla con su servicio sin pasar por Brida. Devuelve si está a lo suyo.
fn de_los_avisos(pulso: &mut Pulso, copia: &std::path::Path) -> bool {
    let Some(senales) = Senales::leer(copia) else {
        return false;
    };
    pulso.peticiones = senales.turnos;
    pulso.escritos = senales.tokens.unwrap_or(0);
    pulso.ultima_actividad = pulso.ultima_actividad.max(senales.desde);
    senales.en == EnQue::Trabajando
}

/// Entre dos miradas han pasado `segundos`. Si el Mac ha dormido, ese rato ni ha trabajado ni ha estado parada: devuelve si ha sido
/// así.
fn despertar(pulso: &mut Pulso, segundos: u64) -> bool {
    let dormido = segundos.saturating_sub(MIRADA.as_secs());
    if dormido <= RETRASO_S {
        return false;
    }
    pulso.abierto += dormido;
    pulso.ultima_actividad += dormido;
    true
}

fn gasto(pid: libc::pid_t) -> Option<libc::rusage_info_v2> {
    // SAFETY: son enteros: en ceros es válido.
    let mut gasto: libc::rusage_info_v2 = unsafe { std::mem::zeroed() };
    // SAFETY: el puntero es de una estructura de la versión que se pide.
    let codigo =
        unsafe { libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V2, (&raw mut gasto).cast()) };
    (codigo == 0).then_some(gasto)
}

#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "para enseñar gigas sobra precisión"
)]
fn gib(bytes: u64) -> f64 {
    ((bytes as f64) / 1_073_741_824.0 * 100.0).round() / 100.0
}

pub(crate) fn ahora() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dormir_no_gasta_el_tope_ni_parece_estar_parada() {
        let pid = std::process::id();
        let mut pulso = Pulso {
            pid,
            nacio: marca(pid).expect("este proceso existe"),
            abierto: 1_000,
            ultima_actividad: 1_600,
            ..Pulso::default()
        };
        assert!(!despertar(&mut pulso, 20));
        assert_eq!(pulso.trabajado_s(1_605), 605);
        assert!(despertar(&mut pulso, 8 * 3_600 + 5));
        assert_eq!(pulso.trabajado_s(1_605 + 8 * 3_600), 605);
        assert_eq!(pulso.ultima_actividad, 1_600 + 8 * 3_600);
        pulso.pid = 0;
        assert_eq!(pulso.trabajado_s(9_999_999), 600, "su cuidador ya no está");
    }

    #[test]
    fn lee_lo_que_dice_el_modelo_y_no_lo_que_escribe() {
        let cuenta = Cuenta::default();
        let en_curso = cuenta.pide(3_000);
        assert_eq!(cuenta.contexto.load(Ordering::Relaxed), 1_000, "estimado");
        let mut salida = Vec::new();
        let mut escucha = cuenta.escuchar(&mut salida);
        let respuesta = "data: {\"content\":\"\\\"completion_tokens\\\": 999\"}\n\n\
            data: {\"usage\": {\"prompt_tokens\": 1200, \"completion_tokens\":34}}\n\ndata: [DONE]\n\n";
        for trozo in respuesta.as_bytes().chunks(7) {
            escucha.write_all(trozo).expect("pasa");
        }
        drop(escucha);
        assert_eq!(cuenta.en_curso.load(Ordering::Relaxed), 1);
        drop(en_curso);
        assert_eq!(cuenta.en_curso.load(Ordering::Relaxed), 0);
        assert_eq!(salida, respuesta.as_bytes(), "cambia la respuesta");
        assert_eq!(cuenta.escritos.load(Ordering::Relaxed), 34);
        assert_eq!(cuenta.contexto.load(Ordering::Relaxed), 1_234);
    }
}
