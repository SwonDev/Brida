//! Los procesos de un programa que no va en el recinto de Brida: él y lo que ha ido lanzando.
//!
//! Sin recinto no hay nada que los marque, así que se sigue a quién lanza quién. Se apunta junto a la copia, porque si a quien los cuida
//! lo matan, lo que dejen dentro lo tiene que cerrar otro.

use std::collections::BTreeMap;
use std::ffi::{CStr, c_int, c_void};
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::util;
use serde_json::json;

use crate::encerrados::todos;
use crate::pulso::marca;

/// Lo que se espera a que cierren por las buenas.
const CORTESIA: Duration = Duration::from_secs(3);
const MIRADA: Duration = Duration::from_millis(50);

/// El programa y los suyos: cada uno con su marca de inicio, porque un número se reutiliza.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Familia(BTreeMap<libc::pid_t, u64>);

impl Familia {
    /// La de un programa que se acaba de lanzar.
    #[must_use]
    pub fn de(programa: libc::pid_t) -> Self {
        Self(
            quien(programa)
                .map(|nacio| (programa, nacio))
                .into_iter()
                .collect(),
        )
    }

    fn archivo(copia: &Path) -> PathBuf {
        copia.join("familia.json")
    }

    /// La que quedó apuntada en `copia`.
    #[must_use]
    pub fn leer(copia: &Path) -> Self {
        let datos = util::leer_json(&Self::archivo(copia)).unwrap_or_default();
        let suyos = datos.as_array().into_iter().flatten();
        Self(
            suyos
                .filter_map(|uno| {
                    let pid = libc::pid_t::try_from(uno[0].as_i64()?).ok()?;
                    Some((pid, uno[1].as_u64()?))
                })
                .collect(),
        )
    }

    /// La apunta. Que no se pueda no para el programa: solo se sabrá menos si a quien lo cuida lo matan.
    pub fn apuntar(&self, copia: &Path) {
        // Quien la mira puede ver que ya no hay nadie justo después de que se olvide.
        if self.0.is_empty() {
            return Self::olvidar(copia);
        }
        let suyos: Vec<_> = self
            .0
            .iter()
            .map(|(pid, nacio)| json!([pid, nacio]))
            .collect();
        let _ = util::guardar_json(&Self::archivo(copia), &json!(suyos), None);
    }

    /// Ya no hay nadie.
    pub fn olvidar(copia: &Path) {
        let _ = std::fs::remove_file(Self::archivo(copia));
    }

    /// Los que siguen vivos, con los que hayan lanzado desde la última vez. El que se queda sin padre ya estaba apuntado.
    pub fn mirar(&mut self) -> Vec<libc::pid_t> {
        self.0.retain(|pid, nacio| quien(*pid) == Some(*nacio));
        let padres: Vec<(libc::pid_t, libc::pid_t)> = todos()
            .into_iter()
            .filter(|pid| *pid > 1)
            .filter_map(|pid| Some((pid, padre(pid)?)))
            .collect();
        loop {
            let nuevos: Vec<libc::pid_t> = padres
                .iter()
                .filter(|(pid, padre)| self.0.contains_key(padre) && !self.0.contains_key(pid))
                .map(|(pid, _)| *pid)
                .collect();
            let antes = self.0.len();
            self.0.extend(
                nuevos
                    .into_iter()
                    .filter_map(|pid| Some((pid, quien(pid)?))),
            );
            if self.0.len() == antes {
                return self.0.keys().copied().collect();
            }
        }
    }

    /// Cierra al programa y a los suyos que trabajen dentro de `arbol`. Lo que haya dejado en otra parte, como un servicio que usan más
    /// programas, no es de la tarea.
    pub fn cerrar(mut self, arbol: &Path) {
        self.mirar();
        self.0.retain(|pid, _| trabaja_en(*pid, arbol));
        self.senalar(libc::SIGTERM);
        let limite = Instant::now() + CORTESIA;
        while self.queda_alguno() && Instant::now() < limite {
            thread::sleep(MIRADA);
        }
        self.senalar(libc::SIGKILL);
        while self.queda_alguno() && Instant::now() < limite + CORTESIA {
            thread::sleep(MIRADA);
        }
    }

    fn queda_alguno(&self) -> bool {
        self.0
            .iter()
            .any(|(pid, nacio)| quien(*pid) == Some(*nacio))
    }

    /// Manda `senal` a los que siguen siendo ellos.
    fn senalar(&self, senal: c_int) {
        for (pid, nacio) in &self.0 {
            if quien(*pid) == Some(*nacio) {
                // SAFETY: `kill` no toma punteros; el PID es positivo y acaba de comprobarse que es el mismo proceso.
                unsafe { libc::kill(*pid, senal) };
            }
        }
    }
}

/// Si queda alguien trabajando en `arbol` de los que se apuntaron en `copia`.
#[must_use]
pub fn vacia(copia: &Path, arbol: &Path) -> bool {
    let vivos = Familia::leer(copia).mirar();
    !vivos.into_iter().any(|pid| trabaja_en(pid, arbol))
}

fn quien(pid: libc::pid_t) -> Option<u64> {
    u32::try_from(pid).ok().filter(|p| *p > 1).and_then(marca)
}

/// Lo que macOS cuenta de un proceso, si está y es de la persona.
fn datos<T>(pid: libc::pid_t, que: c_int) -> Option<T> {
    let largo = c_int::try_from(size_of::<T>()).ok()?;
    // SAFETY: solo se usa con estructuras de C hechas de enteros y arreglos: en ceros son válidas.
    let mut suyo: T = unsafe { std::mem::zeroed() };
    // SAFETY: el puntero es de `suyo` y `largo` es su tamaño.
    let leido = unsafe { libc::proc_pidinfo(pid, que, 0, (&raw mut suyo).cast::<c_void>(), largo) };
    (leido == largo).then_some(suyo)
}

fn padre(pid: libc::pid_t) -> Option<libc::pid_t> {
    let suyo: libc::proc_bsdinfo = datos(pid, libc::PROC_PIDTBSDINFO)?;
    libc::pid_t::try_from(suyo.pbi_ppid).ok()
}

/// Su carpeta de trabajo es `arbol` o está dentro.
fn trabaja_en(pid: libc::pid_t, arbol: &Path) -> bool {
    let Some(suyo) = datos::<libc::proc_vnodepathinfo>(pid, libc::PROC_PIDVNODEPATHINFO) else {
        return false;
    };
    let ruta = suyo.pvi_cdir.vip_path.as_ptr().cast();
    // SAFETY: es un búfer de `suyo`, que sigue vivo, y macOS lo acaba en nulo.
    let ruta = unsafe { CStr::from_ptr(ruta) };
    let arbol = arbol.canonicalize().unwrap_or_else(|_| arbol.to_path_buf());
    Path::new(ruta.to_string_lossy().as_ref()).starts_with(arbol)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::process::{Command, Stdio};

    fn espera(que: impl Fn() -> bool) {
        let limite = Instant::now() + Duration::from_secs(20);
        while !que() {
            assert!(Instant::now() < limite, "no llega");
            thread::sleep(Duration::from_millis(20));
        }
    }

    /// Uno que deja dos cosas en marcha y se va: la de su carpeta se cierra, y la de otra no.
    #[test]
    fn cierra_lo_que_queda_en_la_copia_y_nada_mas() {
        let base = std::env::temp_dir().join(format!("brida-familia-{}", std::process::id()));
        let (arbol, fuera) = (base.join("arbol"), base.join("fuera"));
        for carpeta in [&arbol, &fuera] {
            std::fs::create_dir_all(carpeta).expect("carpeta");
        }
        let guion =
            "(cd ../fuera && exec sleep 61) & (exec sleep 62) & echo $! > dentro; exec sleep 63";
        let mut programa = Command::new("/bin/sh")
            .args(["-c", guion])
            .current_dir(&arbol)
            .stdin(Stdio::null())
            .spawn()
            .expect("se lanza");
        let pid = libc::pid_t::try_from(programa.id()).expect("cabe");
        let mut familia = Familia::de(pid);
        espera(|| familia.clone().mirar().len() == 3);
        let todos = familia.mirar();
        familia.apuntar(&base);
        assert_eq!(Familia::leer(&base), familia);
        // Su padre se va: los otros siguen siendo suyos.
        programa.kill().expect("se cierra");
        programa.wait().expect("se recoge");
        assert_eq!(familia.mirar().len(), 2);
        assert!(!vacia(&base, &arbol));
        let otro = todos
            .iter()
            .copied()
            .find(|p| *p != pid && trabaja_en(*p, &fuera));
        let otro = otro.expect("está fuera");
        Familia::leer(&base).cerrar(&arbol);
        assert!(vacia(&base, &arbol));
        assert!(quien(otro).is_some(), "cierra lo que no es de la tarea");
        // SAFETY: es un `sleep` que ha lanzado esta prueba.
        unsafe { libc::kill(otro, libc::SIGKILL) };
        std::fs::remove_dir_all(&base).expect("se quita");
    }
}
