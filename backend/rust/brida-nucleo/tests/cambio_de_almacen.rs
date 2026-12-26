//! Tras cambiar de almacén empezando de cero, los motores siguen en el disco anterior y se pueden
//! usar. Con dos volúmenes APFS de verdad: la identidad se lee del sistema. Es la pareja de
//! `ConDosDiscosExternos` (`test_bibliotecas.py`), que escribe esta misma configuración.

#![expect(
    clippy::expect_used,
    reason = "si no se puede preparar el escenario, la prueba falla ahí"
)]

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::{PermissionsExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;

use brida_nucleo::{Entorno, RutasBrida, almacenamiento, motores};
use serde_json::{Value, json};

struct Disco {
    punto: PathBuf,
    uuid: String,
}

impl Disco {
    fn montar(base: &Path, nombre: &str) -> Self {
        let punto = base.join(nombre);
        let imagen = base.join(format!("{nombre}.dmg"));
        fs::create_dir(&punto).expect("punto de montaje");
        hdiutil(
            &[
                "create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", nombre,
            ],
            &imagen,
        );
        let texto = punto.display().to_string();
        hdiutil(
            &["attach", "-quiet", "-nobrowse", "-mountpoint", &texto],
            &imagen,
        );
        let ficha = Command::new("/usr/sbin/diskutil")
            .args(["info", &texto])
            .output()
            .expect("diskutil");
        let uuid = String::from_utf8_lossy(&ficha.stdout)
            .lines()
            .find_map(|linea| {
                linea
                    .trim()
                    .strip_prefix("Volume UUID:")
                    .map(str::trim)
                    .map(str::to_owned)
            })
            .expect("UUID del volumen");
        Self { punto, uuid }
    }

    fn asignacion(&self, nombre: &str) -> Value {
        json!({"uuid": self.uuid, "nombre": nombre, "ruta": self.punto})
    }

    fn desmontar(&self) {
        let _ = Command::new("/usr/bin/hdiutil")
            .args(["detach", "-quiet", "-force"])
            .arg(&self.punto)
            .status();
    }
}

impl Drop for Disco {
    fn drop(&mut self) {
        self.desmontar();
    }
}

fn hdiutil(orden: &[&str], imagen: &Path) {
    let salida = Command::new("/usr/bin/hdiutil")
        .args(orden)
        .arg(imagen)
        .output()
        .expect("hdiutil");
    assert!(salida.status.success(), "hdiutil {orden:?}: {salida:?}");
}

/// Resuelve las rutas de Brida como un proceso nuevo, con esta configuración en la casa.
fn rutas(casa: &Path, raices: &Value, almacen: &Value) -> RutasBrida {
    let config = casa.join(".config/brida");
    fs::create_dir_all(&config).expect("carpeta de configuración");
    fs::write(config.join("raices.json"), raices.to_string()).expect("raices.json");
    fs::write(config.join("almacenamiento.json"), almacen.to_string())
        .expect("almacenamiento.json");
    let texto = casa.display().to_string();
    let variables = BTreeMap::from([
        ("HOME".to_owned(), texto.clone()),
        ("BRIDA_TMP".to_owned(), format!("{texto}/tmp")),
    ]);
    RutasBrida::resolver(&Entorno::nuevo(variables, texto)).expect("rutas")
}

#[test]
fn los_motores_del_disco_anterior_se_siguen_pudiendo_usar() {
    let base = std::env::temp_dir().join(format!("brida-cambio-{}", std::process::id()));
    fs::create_dir_all(&base).expect("carpeta de la prueba");
    let base = base.canonicalize().expect("carpeta real");
    let casa = base.join("casa");
    {
        let (viejo, nuevo) = (Disco::montar(&base, "Viejo"), Disco::montar(&base, "Nuevo"));
        let runtimes = viejo.punto.join("AI/runtimes");
        let python = runtimes.join("mlx-vlm/v1/.venv/bin/python");
        fs::create_dir_all(python.parent().expect("carpeta")).expect("motor");
        fs::write(&python, "#!/bin/sh\n").expect("ejecutable");
        fs::set_permissions(&python, fs::Permissions::from_mode(0o755)).expect("permisos");
        symlink("v1", runtimes.join("mlx-vlm/actual")).expect("versión activa");
        fs::create_dir_all(nuevo.punto.join("AI")).expect("biblioteca nueva");

        let raices = json!({"nvme": nuevo.punto.join("AI"), "runtimes": runtimes});
        let registro = json!({"mlx-vlm": {"gestion": "registro", "binario": ".venv/bin/python"}});
        let registro = registro.as_object().expect("registro");
        let destino = runtimes.display().to_string();
        let usable = |almacen: &Value| {
            let rutas = rutas(&casa, &raices, almacen);
            (
                motores::destino_instalable(&rutas, &destino),
                motores::binario(&rutas, registro, "mlx-vlm")
                    .expect("motor")
                    .is_some(),
            )
        };

        let sin_declarar = json!({"version": 1, "troncal": nuevo.asignacion("Nuevo")});
        assert_eq!(
            usable(&sin_declarar),
            (false, false),
            "un disco sin declarar no se usa"
        );
        let declarado = json!({"version": 1, "troncal": nuevo.asignacion("Nuevo"),
            "adicionales": [{"volumen": viejo.asignacion("Viejo"), "tipos": []}]});
        assert_eq!(
            usable(&declarado),
            (true, true),
            "declarado, sus motores valen"
        );
        assert!(
            !almacenamiento::hay_otras_bibliotecas(&rutas(&casa, &raices, &declarado)),
            "el disco de los motores no es una biblioteca"
        );
        viejo.desmontar();
        assert_eq!(usable(&declarado), (false, false), "desconectado, no");
    }
    fs::remove_dir_all(base).expect("limpieza");
}

#[test]
fn una_biblioteca_anterior_la_recorre_el_lector_unico() {
    let base = std::env::temp_dir().join(format!("brida-anterior-{}", std::process::id()));
    fs::create_dir_all(base.join("nueva/AI")).expect("biblioteca");
    let base = base.canonicalize().expect("carpeta real");
    let raices = json!({"nvme": base.join("nueva/AI")});
    let otras = |almacen: Value| {
        almacenamiento::hay_otras_bibliotecas(&rutas(&base.join("casa"), &raices, &almacen))
    };
    let disco = json!({"uuid": "x", "nombre": "Macintosh HD", "ruta": "/"});
    assert!(!otras(
        json!({"version": 1, "adicionales": [{"volumen": disco, "tipos": []}]})
    ));
    assert!(otras(json!({"version": 1, "adicionales": [
        {"volumen": disco, "tipos": [], "bibliotecas": [{"raiz": "/Volumes/Ausente/AI"}]}]})));
    assert!(!otras(json!({"version": 1})));
    fs::create_dir_all(base.join("casa/Brida/AI")).expect("almacén de este Mac");
    assert!(
        otras(json!({"version": 1})),
        "la de este Mac cuenta aunque no esté declarada"
    );
    fs::remove_dir_all(base).expect("limpieza");
}
