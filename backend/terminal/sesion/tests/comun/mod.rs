//! Sesiones de verdad en una carpeta de usar y tirar.
#![allow(dead_code, reason = "cada archivo de pruebas usa una parte")]

use std::{
    fs,
    io::{self, Read, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    process::{Child, Command, ExitStatus, Stdio},
    thread,
    time::{Duration, Instant},
};

use brida_terminal_protocolo::{Medida, Peticion, entrar};
use serde_json::{Value, json};

pub(crate) const AYUDANTE: &str = env!("CARGO_BIN_EXE_brida-terminal-sesion");

pub(crate) struct Casa(pub(crate) PathBuf);

impl Casa {
    pub(crate) fn nueva(nombre: &str) -> Self {
        let casa =
            std::env::temp_dir().join(format!("brida-terminal-{nombre}-{}", std::process::id()));
        fs::create_dir(&casa).expect("se crea");
        Self(casa)
    }

    pub(crate) fn socket(&self) -> PathBuf {
        self.socket_de("una")
    }

    pub(crate) fn socket_de(&self, nombre: &str) -> PathBuf {
        self.0.join(format!("sesiones/{nombre}.sock"))
    }

    /// Empieza a abrir `guion` en la sesión `nombre`, con este entorno además del suyo.
    pub(crate) fn lanzar(&self, nombre: &str, guion: &str, entorno: &[(&str, &str)]) -> Child {
        self.lanzar_con(Command::new(AYUDANTE).arg("--abrir"), nombre, guion, entorno)
    }

    /// Lo mismo, con otra forma de llegar al ayudante.
    pub(crate) fn lanzar_con(
        &self,
        ayudante: &mut Command,
        nombre: &str,
        guion: &str,
        entorno: &[(&str, &str)],
    ) -> Child {
        let orden = self.orden(nombre, guion);
        let mut lanzada = ayudante
            .env_clear()
            .env("HOME", &self.0)
            .env("P", self.0.join("programa"))
            .envs(entorno.iter().copied())
            .stdin(Stdio::from(self.entrada(&orden)))
            .spawn()
            .expect("arranca");
        drop(lanzada.stdin.take());
        lanzada
    }

    /// La orden de abrir `guion` en la sesión `nombre`.
    pub(crate) fn orden(&self, nombre: &str, guion: &str) -> Value {
        json!({
            "socket": self.socket_de(nombre),
            "carpeta": &self.0,
            "historial": 1000,
            "nativo": false,
            "colores": (100..160).collect::<Vec<u8>>(),
            "programa": ["/bin/sh", "-c", guion],
        })
    }

    /// Un socket por el que llega la orden, como lo da Brida.
    fn entrada(&self, orden: &Value) -> std::os::fd::OwnedFd {
        let (mut mia, suya) = UnixStream::pair().expect("se crea");
        let orden = orden.to_string();
        thread::spawn(move || {
            let mut reto = [0; 16];
            if mia.read_exact(&mut reto).is_ok() {
                // Si no se fía de quien se la da, cuelga a medias.
                let _ = mia.write_all(&reto);
                let _ = mia.write_all(orden.as_bytes());
                let _ = mia.shutdown(Shutdown::Write);
                // Abierto hasta que la sesión lo suelte: comprueba otra vez quién hay aquí.
                let _ = io::copy(&mut mia, &mut io::sink());
            }
        });
        suya.into()
    }

    /// Abre `guion` en la sesión «una». Con `$P` puede apuntar su número de proceso.
    pub(crate) fn abrir(&self, guion: &str) {
        let estado = self.lanzar("una", guion, &[]).wait().expect("acaba");
        assert!(estado.success(), "{estado}");
    }

    pub(crate) fn programa(&self) -> libc::pid_t {
        let mut pid = None;
        hasta(10, || {
            pid = fs::read_to_string(self.0.join("programa"))
                .ok()
                .and_then(|p| p.trim().parse().ok());
            pid.is_some()
        });
        pid.expect("el programa dice su número")
    }

    pub(crate) fn vivas(&self) -> Vec<Value> {
        let salida = Command::new(AYUDANTE)
            .arg("--vivas")
            .arg(self.0.join("sesiones"))
            .output()
            .expect("se ejecuta");
        assert!(salida.status.success(), "{salida:?}");
        serde_json::from_slice(&salida.stdout).expect("es una lista")
    }

    pub(crate) fn terminar(&self, nombre: &str) -> ExitStatus {
        Command::new(AYUDANTE)
            .arg("--terminar")
            .arg(self.socket_de(nombre))
            .status()
            .expect("arranca")
    }
}

impl Drop for Casa {
    fn drop(&mut self) {
        drop(fs::remove_dir_all(&self.0));
    }
}

pub(crate) fn hasta(segundos: u64, mut listo: impl FnMut() -> bool) -> bool {
    let desde = Instant::now();
    while desde.elapsed() < Duration::from_secs(segundos) {
        if listo() {
            return true;
        }
        thread::sleep(Duration::from_millis(20));
    }
    false
}

pub(crate) fn vive(pid: libc::pid_t) -> bool {
    // SAFETY: la señal 0 solo pregunta si el proceso existe.
    unsafe { libc::kill(pid, 0) == 0 }
}

pub(crate) fn saludar(socket: &Path) -> UnixStream {
    let mut conexion = entrar(socket).expect("contesta");
    let medida = Medida {
        columnas: 80,
        filas: 24,
        celda_ancho: 8,
        celda_alto: 17,
    };
    Peticion::Saludo {
        medida,
        oscuro: false,
    }
    .enviar(&mut conexion)
    .expect("saluda");
    conexion
}
