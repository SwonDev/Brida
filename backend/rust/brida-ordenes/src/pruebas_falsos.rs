//! Ejecutables falsos para las pruebas de proceso: una carpeta temporal con `lsof` y `ps`
//! simulados que van solos en el PATH, sin el HOME real ni el `lsof` de verdad.

use std::collections::BTreeMap;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use brida_nucleo::tabla_procesos::OpcionesPs;

/// Una carpeta con ejecutables falsos, que se borra al salir de la prueba.
pub(crate) struct Falsos {
    carpeta: PathBuf,
    entorno: BTreeMap<String, String>,
}

impl Falsos {
    /// Una carpeta nueva cuyo PATH es solo ella; cada prueba recibe la suya.
    pub(crate) fn nuevo() -> Self {
        static CONTADOR: AtomicUsize = AtomicUsize::new(0);
        let carpeta = std::env::temp_dir().join(format!(
            "brida-lsof-falsos-{}-{}",
            std::process::id(),
            CONTADOR.fetch_add(1, Ordering::SeqCst)
        ));
        std::fs::create_dir_all(&carpeta).expect("la carpeta de falsos se crea");
        let mut entorno = BTreeMap::new();
        entorno.insert("PATH".to_owned(), carpeta.to_string_lossy().into_owned());
        Self { carpeta, entorno }
    }

    /// Un script ejecutable con este nombre y estos bytes, listo para que el PATH lo encuentre.
    /// Devuelve su ruta, por si la lectura lo invoca por ruta absoluta en vez de por PATH.
    pub(crate) fn script(&self, nombre: &str, contenido: &[u8]) -> PathBuf {
        let ruta = self.carpeta.join(nombre);
        std::fs::write(&ruta, contenido).expect("el script falso se escribe");
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755))
            .expect("el script falso queda ejecutable");
        ruta
    }

    /// Opciones de lectura con el PATH de esta carpeta y el plazo dado.
    pub(crate) fn opciones(&self, plazo: Duration) -> OpcionesPs<'_> {
        OpcionesPs {
            plazo,
            entorno: Some(&self.entorno),
            ..OpcionesPs::default()
        }
    }
}

impl Drop for Falsos {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.carpeta);
    }
}
