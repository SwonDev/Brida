//! Lo que comparten las pruebas del núcleo: una carpeta temporal que se borra sola y unas rutas
//! de Brida aisladas dentro de ella.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use crate::{Entorno, RutasBrida};

/// Carpeta temporal propia de una prueba; se borra al soltarla.
pub(crate) struct TempDir {
    pub(crate) ruta: PathBuf,
}

impl TempDir {
    pub(crate) fn nuevo(etiqueta: &str) -> Self {
        // El reloj no basta: dos pruebas a la vez pueden leer el mismo instante.
        static SIGUIENTE: AtomicU32 = AtomicU32::new(0);
        let base = std::env::temp_dir().join(format!(
            "brida-{etiqueta}-{}-{:x}-{}",
            std::process::id(),
            jiff::Timestamp::now().as_nanosecond(),
            SIGUIENTE.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&base).expect("crear temporal de prueba");
        Self { ruta: base }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.ruta);
    }
}

/// Rutas resueltas con un HOME, un `BRIDA_TMP` y una prueba aislada (`GESTOR_PRUEBA`) bajo `tmp`.
pub(crate) fn rutas_prueba(tmp: &Path) -> RutasBrida {
    let home = tmp.join("home");
    let brida_tmp = tmp.join("btmp");
    let prueba = brida_tmp.join("pruebas-gestor").join("p");
    let nvme = prueba.join("datos");
    std::fs::create_dir_all(&home).expect("crear home");
    std::fs::create_dir_all(&nvme).expect("crear nvme");
    let texto = |ruta: &Path| ruta.to_string_lossy().into_owned();
    let vars = BTreeMap::from([
        ("HOME".to_owned(), texto(&home)),
        ("BRIDA_TMP".to_owned(), texto(&brida_tmp)),
        ("GESTOR_PRUEBA".to_owned(), texto(&prueba)),
        ("GESTOR_PRUEBA_RAIZ".to_owned(), texto(&nvme)),
    ]);
    let entorno = Entorno::nuevo(vars, texto(&home));
    RutasBrida::resolver(&entorno).expect("resolver rutas de prueba")
}
