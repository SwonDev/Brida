//! `volcar_peticion(ident, crudo)`: con `~/.minimax/.volcar-peticiones` (depuración, apagado por
//! defecto), el cuerpo de cada chat tal cual llega del harness se guarda en `~/.minimax/volcado`,
//! para reproducirlo a mano. Los prompts pueden llevar datos del usuario: la carpeta es 700, los
//! archivos 600 y solo quedan los 20 últimos. El archivo no sale de la carpeta: el id va saneado,
//! la carpeta no puede ser un enlace y el archivo se abre sin seguir enlaces. Lo que falla va al
//! registro y no corta la petición.

use std::fs::{DirBuilder, OpenOptions};
use std::io::Write as _;
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::servidor::asegurar::error_py;
use crate::servidor::gestor::{Fallo, Gestor};

/// Cuántos volcados se conservan.
const CONSERVAR: usize = 20;

fn interruptor(gestor: &Gestor) -> PathBuf {
    gestor.home().join(".minimax/.volcar-peticiones")
}

fn carpeta(gestor: &Gestor) -> PathBuf {
    gestor.home().join(".minimax/volcado")
}

/// Si `repr()` de Python escribe `texto` entre comillas simples tal cual: ASCII imprimible sin
/// comillas simples ni barras invertidas.
fn repr_simple(texto: &str) -> bool {
    texto
        .chars()
        .all(|c| (' '..='~').contains(&c) && c != '\'' && c != '\\')
}

/// Lo que esta versión no reproduce del volcado deriva antes de cualquier efecto: con el
/// interruptor encendido, una carpeta que `repr()` escribiría de otra forma en un error, o un
/// nombre en ella que no es UTF-8 (`sorted(os.listdir())` lo ordenaría con sus sustitutos). El
/// id va saneado.
pub(super) fn comprobar(gestor: &Gestor) -> Result<(), Fallo> {
    if !interruptor(gestor).exists() {
        return Ok(());
    }
    let carpeta = carpeta(gestor);
    let simple = carpeta.to_str().is_some_and(repr_simple);
    let nombres_raros = std::fs::read_dir(&carpeta).is_ok_and(|entradas| {
        entradas
            .filter_map(Result::ok)
            .any(|e| e.file_name().to_str().is_none_or(|n| !repr_simple(n)))
    });
    if !simple || nombres_raros {
        return Err(Fallo::NoPortado("un volcado de peticiones con rutas raras"));
    }
    Ok(())
}

/// `volcar_peticion(ident, crudo)`.
pub(super) fn volcar(gestor: &Gestor, ident: &str, crudo: &[u8]) {
    if !interruptor(gestor).exists() {
        return;
    }
    if let Err(error) = escribir(&carpeta(gestor), &nombre(ident), crudo) {
        gestor.log(&format!("no pude volcar la petición: {error}"));
    }
}

/// `re.sub(r"[^A-Za-z0-9_-]", "_", ident)`: el id en el nombre del archivo, sin separadores ni
/// puntos (un id del catálogo puede llevar `/` o `..`).
fn ident_seguro(ident: &str) -> String {
    ident
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '_' || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

/// El nombre del volcado: la fecha local, los milisegundos y el id saneado.
fn nombre(ident: &str) -> String {
    let fecha = jiff::ZonedDateTime::now()
        .strftime("%Y%m%d-%H%M%S")
        .to_string();
    let milisegundos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() % 1000);
    format!("{fecha}-{milisegundos:03}-{}.json", ident_seguro(ident))
}

/// `makedirs(mode=0o700, exist_ok=True)`, que no sea un enlace, el archivo `nombre` abierto sin
/// seguir enlaces y sin salir de la carpeta, y la poda de los más antiguos por nombre. El error es
/// el `str()` del `OSError` del original.
fn escribir(carpeta: &Path, nombre: &str, crudo: &[u8]) -> Result<(), String> {
    let texto = |ruta: &Path| ruta.to_string_lossy().into_owned();
    if let Err(error) = DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(carpeta)
    {
        // Como `makedirs` con `exist_ok`, lo que ya existe y no es una carpeta da `EEXIST`.
        return Err(error_py(&error, &texto(carpeta)));
    }
    if std::fs::symlink_metadata(carpeta).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err(format!(
            "[Errno {}] la carpeta del volcado es un enlace: '{}'",
            libc::ELOOP,
            texto(carpeta)
        ));
    }
    let ruta = carpeta.join(nombre);
    // `os.path.dirname(os.path.normpath(ruta))`: con el id saneado no puede pasar.
    let dentro = Path::new(nombre)
        .components()
        .map(|c| matches!(c, std::path::Component::Normal(_)))
        .eq([true]);
    if !dentro {
        return Err(format!(
            "[Errno {}] el volcado saldría de su carpeta: '{}'",
            libc::EXDEV,
            texto(&ruta)
        ));
    }
    let mut archivo = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&ruta)
        .map_err(|e| error_py(&e, &texto(&ruta)))?;
    archivo
        .write_all(crudo)
        .map_err(|e| crate::servidor::proxy::errno_py(&e))?;
    drop(archivo);
    let mut nombres: Vec<String> = std::fs::read_dir(carpeta)
        .map_err(|e| error_py(&e, &texto(carpeta)))?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .collect();
    nombres.sort();
    let sobran = nombres.len().saturating_sub(CONSERVAR);
    for nombre in &nombres[..sobran] {
        let viejo = carpeta.join(nombre);
        std::fs::remove_file(&viejo).map_err(|e| error_py(&e, &texto(&viejo)))?;
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// Una carpeta propia de la prueba, que se borra al acabar.
    struct Raiz(PathBuf);

    impl Raiz {
        fn nueva(nombre: &str) -> Self {
            let ruta =
                std::env::temp_dir().join(format!("brida-volcado-{nombre}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&ruta);
            std::fs::create_dir_all(&ruta).unwrap();
            Self(ruta)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for Raiz {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// Guarda el cuerpo con permisos 600 en una carpeta 700 y deja solo los 20 últimos por nombre.
    #[test]
    fn guarda_y_poda_los_mas_antiguos() {
        use std::os::unix::fs::PermissionsExt as _;
        let raiz = Raiz::nueva("poda");
        let carpeta = raiz.path().join("volcado");
        std::fs::create_dir(&carpeta).unwrap();
        for i in 0..21 {
            std::fs::write(carpeta.join(format!("20000101-000000-{i:03}-x.json")), "").unwrap();
        }
        escribir(&carpeta, "z-m.json", b"{}").unwrap();
        let mut nombres: Vec<String> = std::fs::read_dir(&carpeta)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        nombres.sort();
        assert_eq!(nombres.len(), 20);
        assert_eq!(nombres[0], "20000101-000000-002-x.json");
        let nuevo = carpeta.join(nombres.last().unwrap());
        assert!(nombres.last().unwrap().ends_with("-m.json"));
        assert_eq!(std::fs::read(&nuevo).unwrap(), b"{}");
        let modo = |r: &Path| std::fs::metadata(r).unwrap().permissions().mode() & 0o777;
        assert_eq!(modo(&nuevo), 0o600);
        let otra = raiz.path().join("otra/volcado");
        escribir(&otra, "m.json", b"").unwrap();
        assert_eq!(modo(&otra), 0o700);
    }

    #[test]
    fn una_carpeta_que_es_un_archivo_falla_como_makedirs() {
        let raiz = Raiz::nueva("archivo");
        let carpeta = raiz.path().join("volcado");
        std::fs::write(&carpeta, "x").unwrap();
        let error = escribir(&carpeta, "m.json", b"").unwrap_err();
        assert_eq!(
            error,
            format!("[Errno 17] File exists: '{}'", carpeta.display())
        );
    }

    /// El id va saneado: «X-../../../fuera.json» acabaría fuera con la carpeta «X-..». Un nombre
    /// que aun así saliera de la carpeta se rechaza.
    #[test]
    fn el_volcado_no_sale_de_su_carpeta() {
        assert_eq!(ident_seguro("../../../fuera"), "_________fuera");
        assert_eq!(ident_seguro("ñ x/y.z"), "__x_y_z");
        assert!(nombre("../x").ends_with("-___x.json"));
        let raiz = Raiz::nueva("ident");
        let carpeta = raiz.path().join("volcado");
        std::fs::create_dir_all(carpeta.join("X-..")).unwrap();
        let error = escribir(&carpeta, "X-../../fuera.json", b"").unwrap_err();
        assert_eq!(
            error,
            format!(
                "[Errno 18] el volcado saldría de su carpeta: '{}'",
                carpeta.join("X-../../fuera.json").display()
            )
        );
        assert!(!raiz.path().join("fuera.json").exists());
    }

    /// Ni una carpeta que es un enlace ni un enlace con el nombre del archivo se siguen.
    #[test]
    fn no_sigue_enlaces() {
        let raiz = Raiz::nueva("enlaces");
        let fuera = raiz.path().join("fuera.json");
        std::fs::write(&fuera, "intacto").unwrap();
        let carpeta = raiz.path().join("volcado");
        std::fs::create_dir(&carpeta).unwrap();
        let enlace = carpeta.join("x-m.json");
        std::os::unix::fs::symlink(&fuera, &enlace).unwrap();
        let error = escribir(&carpeta, "x-m.json", b"").unwrap_err();
        assert!(error.starts_with("[Errno 62] "), "{error}");
        assert_eq!(std::fs::read(&fuera).unwrap(), b"intacto");
        let enlazada = raiz.path().join("enlazada");
        std::os::unix::fs::symlink(&carpeta, &enlazada).unwrap();
        let error = escribir(&enlazada, "y.json", b"").unwrap_err();
        assert_eq!(
            error,
            format!(
                "[Errno 62] la carpeta del volcado es un enlace: '{}'",
                enlazada.display()
            )
        );
        assert!(!carpeta.join("y.json").exists());
    }
}
