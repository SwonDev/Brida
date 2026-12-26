//! El ciclo launchd de los servicios de modelo que comparten la barra, el gestor y el
//! sincronizador (`rutas.py`): las marcas de parada deliberada y el cerrojo de cada servicio.

use std::path::Path;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value};

use crate::{Cerrojo, Error, RutasBrida, atomico, ejecutar, json_py};

/// `CERROJO_ARRANQUE_S`: lo que espera un arranque pedido a que termine una recarga corta.
pub const CERROJO_ARRANQUE: Duration = Duration::from_secs(30);

/// Lo que se lee como mucho de `launchctl`.
const LIMITE_SALIDA: usize = 1024 * 1024;

/// Cada cuánto se reintenta el cerrojo de un servicio ocupado.
const REINTENTO: Duration = Duration::from_millis(50);

/// `launchctl bootstrap` con 37 (`EALREADY`): otro proceso lo está registrando en este momento.
const REGISTRO_EN_CURSO: i32 = 37;

/// Qué pasó al registrar de nuevo un servicio que no se pudo encender ([`registrar_si_falta`]).
#[non_exhaustive]
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Registro {
    /// Ya está registrado: tiene sentido repetir el encendido.
    Hecho,
    /// launchd ya lo conocía: el fallo del encendido es otro.
    Conocido,
    /// Falta su archivo, que es este.
    SinArchivo(String),
    /// launchd no lo registró, con su motivo.
    Rechazado(String),
}

/// Vuelve a registrar `etiqueta` si launchd no la conoce. macOS retira los servicios registrados desde una aplicación al cerrarla; el plist
/// sigue en su carpeta, pero `kickstart` ya no encuentra el servicio.
///
/// # Errors
///
/// Si `launchctl` no se puede ejecutar.
pub fn registrar_si_falta(rutas: &RutasBrida, uid: u32, etiqueta: &str) -> Result<Registro, Error> {
    let dominio = format!("gui/{uid}");
    let servicio = format!("{dominio}/{etiqueta}");
    let conocido = || {
        Ok::<_, Error>(
            ejecutar("launchctl", &["print", &servicio], LIMITE_SALIDA)?.codigo == Some(0),
        )
    };
    let plist = format!("{}/{etiqueta}.plist", rutas.agentes());
    if conocido()? {
        return Ok(Registro::Conocido);
    }
    if !Path::new(&plist).is_file() {
        return Ok(Registro::SinArchivo(plist));
    }
    let registro = ejecutar("launchctl", &["bootstrap", &dominio, &plist], LIMITE_SALIDA)?;
    if matches!(registro.codigo, Some(0 | REGISTRO_EN_CURSO)) || conocido()? {
        return Ok(Registro::Hecho);
    }
    let motivo = String::from_utf8_lossy(&registro.stderr).trim().to_owned();
    Ok(Registro::Rechazado(motivo))
}

/// Si las marcas de parada se leen aquí igual que en Python: no hay archivo, o es un objeto JSON
/// que `serde_json` conserva sin pérdida. Con un archivo ilegible el original avisa con el texto de
/// su excepción, y con uno que solo Python entiende (`NaN`) lo reescribiría: en los dos casos la
/// orden la debe responder él.
#[must_use]
pub fn paradas_fieles(rutas: &RutasBrida) -> bool {
    match std::fs::read(rutas.paradas_deliberadas()) {
        Err(error) => error.kind() == std::io::ErrorKind::NotFound,
        Ok(bytes) => std::str::from_utf8(&bytes)
            .ok()
            .and_then(|texto| serde_json::from_str::<Value>(texto).ok())
            .is_some_and(|valor| valor.is_object() && json_py::fiel(&valor)),
    }
}

/// `marcar_parada_deliberada`: el usuario paró este servicio a propósito y la autorreparación no
/// lo revive hasta que lo vuelva a arrancar. Exige [`paradas_fieles`]: con unas marcas ilegibles
/// no escribe nada.
///
/// # Errors
///
/// `Io` si no se pueden tomar el cerrojo, leer las marcas o escribirlas.
pub fn marcar_parada_deliberada(rutas: &RutasBrida, etiqueta: &str) -> Result<(), Error> {
    let _cerrojo = cerrojo_paradas(rutas)?;
    let mut marcas = leer_paradas(rutas).ok_or_else(|| {
        Error::io(
            "leer las paradas deliberadas",
            std::io::ErrorKind::InvalidData.into(),
        )
    })?;
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    marcas.insert(etiqueta.to_owned(), Value::from(ahora));
    escribir_paradas(rutas, &marcas)
}

/// `olvidar_parada_deliberada`: el usuario ha vuelto a arrancar el servicio. Unas marcas que no se
/// pueden leer cuentan como ninguna, igual que en el original.
///
/// # Errors
///
/// `Io` si no se pueden tomar el cerrojo o escribir las marcas que quedan.
pub fn olvidar_parada_deliberada(rutas: &RutasBrida, etiqueta: &str) -> Result<(), Error> {
    let _cerrojo = cerrojo_paradas(rutas)?;
    let mut marcas = leer_paradas(rutas).unwrap_or_default();
    if marcas.shift_remove(etiqueta).is_none() {
        return Ok(());
    }
    if marcas.is_empty() {
        let _ = std::fs::remove_file(rutas.paradas_deliberadas());
        return Ok(());
    }
    escribir_paradas(rutas, &marcas)
}

/// `cerrojo_servicio(etiqueta, plazo)`: la sección crítica del ciclo launchd de un servicio, que
/// comparten los arranques pedidos, la recarga verificada y el sincronizador. `None` si otro
/// arranque o una recarga siguen en curso cuando vence `plazo` (`ServicioEnCurso`).
///
/// # Errors
///
/// `Io` si no se puede crear o abrir el archivo del cerrojo.
pub fn cerrojo_servicio(
    rutas: &RutasBrida,
    etiqueta: &str,
    plazo: Duration,
) -> Result<Option<Cerrojo>, Error> {
    let carpeta = rutas.logs_servicios();
    crear_carpeta(Path::new(&carpeta))?;
    let ruta = Path::new(&carpeta).join(format!("servicio-{etiqueta}.lock"));
    crear_archivo(&ruta)?;
    let fin = Instant::now() + plazo;
    loop {
        match Cerrojo::intentar(&ruta) {
            Ok(cerrojo) => return Ok(Some(cerrojo)),
            Err(Error::CerrojoOcupado { .. }) if Instant::now() < fin => thread::sleep(REINTENTO),
            Err(Error::CerrojoOcupado { .. }) => return Ok(None),
            Err(otro) => return Err(otro),
        }
    }
}

/// `_cerrojo_paradas`: dos escritores de las marcas (el servidor y el sincronizador) no se pisan.
fn cerrojo_paradas(rutas: &RutasBrida) -> Result<Cerrojo, Error> {
    let paradas = rutas.paradas_deliberadas();
    let carpeta = Path::new(&paradas)
        .parent()
        .unwrap_or_else(|| Path::new("/"));
    crear_carpeta(carpeta)?;
    let ruta = carpeta.join("paradas-deliberadas.lock");
    crear_archivo(&ruta)?;
    Cerrojo::tomar(&ruta)
}

/// Las marcas (etiqueta → hora); un archivo que falta son ninguna. `None` si no se pueden leer o
/// no son un objeto.
fn leer_paradas(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    match std::fs::read(rutas.paradas_deliberadas()) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Some(Map::new()),
        Err(_) => None,
        Ok(bytes) => match serde_json::from_slice::<Value>(&bytes).ok()? {
            Value::Object(marcas) => Some(marcas),
            _ => None,
        },
    }
}

/// `_escribir_paradas`: a `<archivo>.tmp` con `indent=2` y `os.replace`, sin salto final.
fn escribir_paradas(rutas: &RutasBrida, marcas: &Map<String, Value>) -> Result<(), Error> {
    let destino = rutas.paradas_deliberadas();
    let texto = json_py::volcar_con_sangria(&Value::Object(marcas.clone()), 2);
    atomico::escribir(Path::new(&destino), texto.as_bytes())
}

/// Crea el archivo del cerrojo como el `open(ruta, "a+")` del original (permisos según la máscara
/// del proceso), antes de que [`Cerrojo`] lo abra.
fn crear_archivo(ruta: &Path) -> Result<(), Error> {
    std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(ruta)
        .map(drop)
        .map_err(|causa| Error::io(format!("crear {}", ruta.display()), causa))
}

fn crear_carpeta(carpeta: &Path) -> Result<(), Error> {
    std::fs::create_dir_all(carpeta)
        .map_err(|causa| Error::io(format!("crear {}", carpeta.display()), causa))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn leer(rutas: &RutasBrida) -> String {
        std::fs::read_to_string(rutas.paradas_deliberadas()).expect("marcas")
    }

    /// La prueba se relanza a sí misma con un `launchctl` de mentira en el PATH: el real no se toca.
    #[test]
    fn un_servicio_que_launchd_perdio_se_vuelve_a_registrar() {
        use std::os::unix::fs::PermissionsExt;

        const HIJA: &str = "BRIDA_PRUEBA_REGISTRO";
        if let Ok(carpeta) = std::env::var(HIJA) {
            let rutas = rutas_prueba(Path::new(&carpeta));
            let registrar = || registrar_si_falta(&rutas, 501, "ai.prueba.m").expect("launchctl");
            assert!(
                matches!(registrar(), Registro::SinArchivo(_)),
                "sin plist no hay nada que registrar"
            );
            std::fs::create_dir_all(rutas.agentes()).expect("carpeta");
            std::fs::write(format!("{}/ai.prueba.m.plist", rutas.agentes()), "").expect("plist");
            assert_eq!(
                registrar(),
                Registro::Hecho,
                "lo registra y pide repetir el encendido"
            );
            assert_eq!(
                registrar(),
                Registro::Conocido,
                "ya registrado: el fallo del encendido es otro"
            );
            return;
        }
        let tmp = TempDir::nuevo("registro");
        let falso = tmp.ruta.join("launchctl");
        let orden = "#!/bin/sh\ncd \"$BRIDA_PRUEBA_REGISTRO\" || exit 9\n\
                     [ \"$1\" = print ] && { [ -e registrado ]; exit; }\n\
                     [ \"$1 $2\" = 'bootstrap gui/501' ] && : > registrado\n";
        std::fs::write(&falso, orden).expect("launchctl falso");
        std::fs::set_permissions(&falso, std::fs::Permissions::from_mode(0o755)).expect("permiso");
        let hija = std::process::Command::new(std::env::current_exe().expect("prueba"))
            .args([
                "--exact",
                "servicios::pruebas::un_servicio_que_launchd_perdio_se_vuelve_a_registrar",
            ])
            .env(HIJA, &tmp.ruta)
            .env("PATH", format!("{}:/usr/bin:/bin", tmp.ruta.display()))
            .output()
            .expect("prueba hija");
        let salida = String::from_utf8_lossy(&hija.stdout);
        assert!(
            hija.status.success() && salida.contains("1 passed"),
            "{salida}"
        );
    }

    #[test]
    fn marcar_y_olvidar_conservan_el_orden_y_la_forma_del_original() {
        let tmp = TempDir::nuevo("paradas");
        let rutas = rutas_prueba(&tmp.ruta);
        assert!(
            paradas_fieles(&rutas),
            "sin archivo no hay nada que derivar"
        );
        std::fs::create_dir_all(
            Path::new(&rutas.paradas_deliberadas())
                .parent()
                .expect("carpeta"),
        )
        .expect("carpeta");
        std::fs::write(rutas.paradas_deliberadas(), r#"{"a": 1.5, "b": 2}"#).expect("semilla");
        marcar_parada_deliberada(&rutas, "a").expect("marcar");
        marcar_parada_deliberada(&rutas, "c").expect("marcar");
        let texto = leer(&rutas);
        let claves: Vec<String> = serde_json::from_str::<Map<String, Value>>(&texto)
            .expect("JSON")
            .keys()
            .cloned()
            .collect();
        assert_eq!(
            claves,
            ["a", "b", "c"],
            "una marca repetida no cambia de sitio"
        );
        assert!(texto.starts_with("{\n  \"a\": "), "indent=2: {texto}");
        olvidar_parada_deliberada(&rutas, "a").expect("olvidar");
        assert!(
            leer(&rutas).starts_with("{\n  \"b\": 2,"),
            "se quita sin reordenar"
        );
        olvidar_parada_deliberada(&rutas, "b").expect("olvidar");
        olvidar_parada_deliberada(&rutas, "c").expect("olvidar");
        assert!(
            !Path::new(&rutas.paradas_deliberadas()).exists(),
            "sin marcas el archivo desaparece"
        );
    }

    #[test]
    fn unas_marcas_que_solo_python_lee_las_responde_el_original() {
        let tmp = TempDir::nuevo("paradas-raras");
        let rutas = rutas_prueba(&tmp.ruta);
        let ruta = rutas.paradas_deliberadas();
        std::fs::create_dir_all(Path::new(&ruta).parent().expect("carpeta")).expect("carpeta");
        for texto in ["{mal", "[1]", r#"{"a": NaN}"#, r#"{"a": 1e400}"#] {
            std::fs::write(&ruta, texto).expect("semilla");
            assert!(!paradas_fieles(&rutas), "{texto}");
        }
    }

    #[test]
    fn un_servicio_ocupado_vence_el_plazo_sin_tomar_el_cerrojo() {
        let tmp = TempDir::nuevo("cerrojo-servicio");
        let rutas = rutas_prueba(&tmp.ruta);
        let primero = cerrojo_servicio(&rutas, "ai.prueba", Duration::ZERO).expect("cerrojo");
        assert!(primero.is_some());
        let segundo =
            cerrojo_servicio(&rutas, "ai.prueba", Duration::from_millis(120)).expect("cerrojo");
        assert!(segundo.is_none(), "otro arranque en curso");
        drop(primero);
        assert!(
            cerrojo_servicio(&rutas, "ai.prueba", Duration::ZERO)
                .expect("cerrojo")
                .is_some()
        );
    }
}
