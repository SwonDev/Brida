//! `modelos-recomendar [--si-vieja]` y `modelos-control recomendaciones --refrescar`: lanzar y
//! guardar el cálculo de las recomendaciones. Aquí se responde lo que no calcula: un resultado
//! que aún no caducó con `--si-vieja`, un cálculo ya en marcha (su cerrojo está tomado) y el
//! lanzamiento en segundo plano de `--refrescar`. El cálculo en sí está en [`super::calcular`];
//! lo que este no reproduce vuelve al original entero.

use std::os::unix::fs::MetadataExt as _;
use std::os::unix::process::CommandExt as _;
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::argumentos::{self, Revision};
use brida_nucleo::cantidades;
use brida_nucleo::memoria_sistema::presion_memoria;
use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::{Cerrojo, Entorno, Error, RutasBrida, panel, util};
use serde_json::{Map, Value};

use super::super::{linea, preparar};
use crate::servidor::probar::{DIARIO_PUERTA, cwd_seguro};

/// `vieja(horas=12)`: el último cálculo caduca a las 12 horas.
const CADUCA: Duration = Duration::from_hours(12);
/// El `plazo_s` del cerrojo del cálculo.
const PLAZO: Duration = Duration::from_millis(50);

/// `modelos-recomendar …`, o `None` si lo responde el original.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos::revisar(argumentos, &["--si-vieja"], &[]) != Revision::Seguir {
        return None;
    }
    let rutas = crate::paquete::resolver().ok()?;
    let respuesta = responder(&rutas, argumentos);
    if respuesta.is_some() {
        rutas.limpiar_scratch_aislado();
    }
    respuesta
}

/// Lo que hace `modelos-recomendar` antes de calcular.
enum Paso {
    /// Termina sin calcular: el resultado es reciente o ya se está calculando.
    Hecho,
    /// Hay que calcular con el cerrojo tomado.
    Calcular(Cerrojo),
}

/// `modelos-recomendar`: el cálculo con el cerrojo tomado, su resumen y el aviso al panel con el
/// cerrojo ya suelto. `None` si lo resuelve el original (el cerrojo se suelta antes).
fn responder(rutas: &RutasBrida, argumentos: &[String]) -> Option<ExitCode> {
    responder_en(
        rutas,
        argumentos,
        || presion_memoria(rutas),
        &mut std::io::stdout(),
    )?;
    Some(ExitCode::SUCCESS)
}

/// [`responder`] con la presión de memoria y la salida dadas (el diferencial fija las dos).
pub(crate) fn responder_en(
    rutas: &RutasBrida,
    argumentos: &[String],
    presion: impl FnOnce() -> Option<u64>,
    salida: &mut dyn std::io::Write,
) -> Option<()> {
    let cerrojo = match preparar_calculo(rutas, argumentos)? {
        Paso::Hecho => return Some(()),
        Paso::Calcular(cerrojo) => cerrojo,
    };
    let resultado = super::calcular::calcular(rutas, presion()).ok()?;
    let resumen = resumen(&resultado)?;
    linea(salida, &resumen);
    drop(cerrojo);
    panel::avisar(rutas, "modelos-recomendar");
    Some(())
}

/// `--si-vieja` con un resultado reciente, o el cerrojo del cálculo: `None` si no se abre.
fn preparar_calculo(rutas: &RutasBrida, argumentos: &[String]) -> Option<Paso> {
    if argumentos.iter().any(|a| a == "--si-vieja") && !vieja(&rutas.estado("recomendaciones.json"))
    {
        return Some(Paso::Hecho);
    }
    // `os.makedirs(rutas.ESTADO)`: el cerrojo crea su carpeta, que es esa.
    match tomar(Path::new(&rutas.estado("recomendaciones.lock"))) {
        Ok(cerrojo) => Some(Paso::Calcular(cerrojo)),
        // Ya se está calculando.
        Err(Error::CerrojoOcupado { .. }) => Some(Paso::Hecho),
        // Un cerrojo que no se abre: el original.
        Err(_) => None,
    }
}

/// Lo que imprime el original tras calcular: `N recomendados de M evaluados` y hasta seis
/// candidatos con su tamaño, velocidad y contexto. `None` con valores que no tienen esa forma.
fn resumen(r: &Map<String, Value>) -> Option<String> {
    let candidatos = r.get("candidatos")?.as_array()?;
    let evaluados = r.get("evaluados")?.as_u64()?;
    let mut lineas = vec![format!(
        "{} recomendados de {evaluados} evaluados",
        candidatos.len()
    )];
    for c in candidatos.iter().take(6) {
        let repo = c.get("repo")?.as_str()?;
        // `bytes / 1024**3`: el tamaño entero se convierte exacto o lo resuelve el original.
        let bytes = c.get("bytes")?;
        bytes.as_i64().filter(|b| b.unsigned_abs() <= 1 << 53)?;
        let tamano = cantidades::disco(bytes.as_f64()?, "es");
        let tok_s = match c.get("tok_s")? {
            Value::Null => 0.0,
            t => t.as_f64()?,
        };
        let contexto = c.get("contexto")?.as_i64()?;
        lineas.push(format!(
            "  {repo}: {tamano}, ~{tok_s:.0} tok/s, {}K",
            contexto.div_euclid(1024)
        ));
    }
    Some(lineas.join("\n"))
}

/// `cerrojo(ruta, no_bloqueante=True, plazo_s=0.05)`: un intento y, si está tomado, otro cuando
/// vence el plazo.
fn tomar(ruta: &Path) -> Result<Cerrojo, Error> {
    let limite = Instant::now() + PLAZO;
    loop {
        match Cerrojo::intentar(ruta) {
            Err(Error::CerrojoOcupado { .. }) if Instant::now() < limite => {
                std::thread::sleep(PLAZO.min(limite.saturating_duration_since(Instant::now())));
            }
            otro => return otro,
        }
    }
}

/// `vieja()`: falta o no es de las últimas 12 h.
fn vieja(salida: &str) -> bool {
    std::fs::metadata(salida)
        .and_then(|m| m.modified())
        .map_or(true, |hora| {
            let segundos = |t: SystemTime| {
                t.duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs_f64()
            };
            !util::reciente(
                segundos(hora),
                CADUCA.as_secs_f64(),
                segundos(SystemTime::now()),
            )
        })
}

/// `rutas.acceso_admite_esta_brida(ejecutable)`: si «Acceso almacenamiento» abre las órdenes de esta
/// Brida. Los de versiones anteriores, que no dicen de quién se fían, abren cualquiera.
fn admite_esta_brida(ejecutable: &str, orden: &str, marca_rechazo: &str) -> bool {
    let carpeta = |ruta: &str| Some(Path::new(ruta).parent()?.parent()?.to_path_buf());
    let instalacion = carpeta(ejecutable)
        .and_then(|contenido| plist::Value::from_file(contenido.join("Info.plist")).ok())
        .and_then(|datos| {
            Some(
                datos
                    .as_dictionary()?
                    .get("BridaInstalacion")?
                    .as_string()?
                    .to_owned(),
            )
        })
        .filter(|instalacion| !instalacion.is_empty());
    let Some(instalacion) = instalacion else {
        return true;
    };
    let Some(backend) = carpeta(orden).and_then(|b| b.canonicalize().ok()) else {
        return false;
    };
    if instalacion == "firma" {
        return backend
            .to_str()
            .and_then(|b| b.strip_suffix("/Contents/Resources/backend"))
            .is_some_and(|app| {
                Path::new(app).extension().is_some_and(|e| e == "app")
                    && !rechazada(app, marca_rechazo)
            });
    }
    Path::new(&instalacion)
        .canonicalize()
        .is_ok_and(|suya| suya == backend)
}

/// `rutas.acceso_rechazado()`: el auxiliar no quiso abrir esta misma copia de Brida, porque no está
/// entera.
fn rechazada(app: &str, marca: &str) -> bool {
    let Ok(datos) = std::fs::metadata(app) else {
        return false;
    };
    std::fs::read(marca)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .is_some_and(|marca| {
            marca.get("instalacion") == Some(&serde_json::json!([datos.dev(), datos.ino()]))
        })
}

/// `recomendaciones --refrescar`: `_lanzar_detached([orden_propia("modelos-recomendar")])`, con el
/// lanzador de Acceso total al disco si está instalado.
pub(super) fn refrescar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let entorno = Entorno::del_proceso().ok()?;
    let home = entorno.expandir("~");
    let acceso = format!(
        "{home}/Applications/Acceso almacenamiento.app/Contents/MacOS/acceso-almacenamiento"
    );
    let propia = orden_propia(&rutas, "modelos-recomendar");
    let mut orden = Vec::new();
    if Path::new(&acceso).is_file() {
        // El de otra Brida rechaza las órdenes de esta: la orden va con los permisos de quien la lanza.
        if admite_esta_brida(&acceso, &propia, &rutas.marca_acceso_rechazado()) {
            orden.push(acceso);
        }
    } else if !rutas.aislado() {
        linea(
            &mut std::io::stderr().lock(),
            "Falta el auxiliar con Acceso total al disco que usa Brida: reinstálalo desde la app y \
             vuelve a intentarlo.",
        );
        rutas.limpiar_scratch_aislado();
        return Some(ExitCode::from(1));
    }
    orden.push(propia);
    // `cwd_seguro()`: `abspath(BRIDA_TMP)/cwd-seguro`.
    let carpeta = cwd_seguro(&std::path::absolute(rutas.tmp()).ok()?)?;
    let mut hijo = Command::new(&orden[0]);
    // `{**os.environ, "PATH": …}` del original, que no ve el diario de la puerta.
    hijo.args(&orden[1..])
        .env_remove(DIARIO_PUERTA)
        .env(
            "PATH",
            format!("{home}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"),
        )
        .current_dir(carpeta)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let nueva_sesion = || {
        // SAFETY: `setsid` no tiene precondiciones.
        if unsafe { libc::setsid() } == -1 {
            return Err(std::io::Error::last_os_error());
        }
        Ok(())
    };
    // SAFETY: el cierre solo llama a `setsid`, que es async-signal-safe y no toca memoria del padre.
    unsafe {
        hijo.pre_exec(nueva_sesion);
    }
    // Si no arranca, el original lanzaría la excepción de `Popen`: que la dé él.
    hijo.spawn().ok()?;
    linea(
        &mut std::io::stdout().lock(),
        "Buscando modelos para este Mac en segundo plano",
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

#[cfg(test)]
mod pruebas {
    use super::{CADUCA, PLAZO, Paso, admite_esta_brida, preparar_calculo, tomar, vieja};
    use brida_nucleo::{Cerrojo, Entorno, Error, RutasBrida};
    use std::collections::BTreeMap;
    use std::os::unix::fs::MetadataExt as _;
    use std::path::Path;
    use std::time::{Duration, Instant, SystemTime};

    fn carpeta(nombre: &str) -> std::path::PathBuf {
        let carpeta =
            std::env::temp_dir().join(format!("brida-recomendar-{nombre}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&carpeta);
        std::fs::create_dir_all(&carpeta).unwrap();
        carpeta
    }

    #[test]
    fn el_auxiliar_de_otra_brida_no_se_usa() {
        let base = carpeta("acceso").canonicalize().unwrap();
        let contenido = base.join("Acceso.app/Contents");
        let backend = base.join("Brida.app/Contents/Resources/backend");
        for carpeta in [
            contenido.join("MacOS"),
            backend.join("bin"),
            base.join("otra"),
        ] {
            std::fs::create_dir_all(carpeta).unwrap();
        }
        let ejecutable = contenido.join("MacOS/acceso").to_str().unwrap().to_owned();
        let marca = base.join("acceso-rechazado.json");
        let admite = |orden: &Path| {
            admite_esta_brida(
                &ejecutable,
                orden.to_str().unwrap(),
                marca.to_str().unwrap(),
            )
        };
        let orden = backend.join("bin/modelos-recomendar");
        assert!(admite(&orden), "uno anterior abre cualquiera");
        for (instalacion, esperado) in [
            (backend.to_str().unwrap(), true),
            (base.join("otra").to_str().unwrap(), false),
            ("/no-existe", false),
            ("firma", true),
        ] {
            let mut datos = plist::Dictionary::new();
            datos.insert("BridaInstalacion".into(), instalacion.into());
            plist::Value::Dictionary(datos)
                .to_file_xml(contenido.join("Info.plist"))
                .unwrap();
            assert_eq!(admite(&orden), esperado, "{instalacion}");
        }
        assert!(!admite(&base.join("otra/bin/modelos-recomendar")));
        let app = std::fs::metadata(base.join("Brida.app")).unwrap();
        for (nodo, esperado) in [(app.ino(), false), (app.ino() + 1, true)] {
            let rechazo = serde_json::json!({"instalacion": [app.dev(), nodo]});
            std::fs::write(&marca, rechazo.to_string()).unwrap();
            assert_eq!(admite(&orden), esperado, "rechazó la copia {nodo}");
        }
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn caduca_a_las_doce_horas() {
        let base = carpeta("vieja");
        let salida = base.join("recomendaciones.json");
        let texto = salida.to_str().unwrap();
        assert!(vieja(texto), "sin resultado hay que calcular");
        std::fs::write(&salida, "{}").unwrap();
        assert!(!vieja(texto));
        let fijar = |edad: Duration| {
            let archivo = std::fs::File::options().write(true).open(&salida).unwrap();
            archivo
                .set_modified(SystemTime::now().checked_sub(edad).unwrap())
                .unwrap();
        };
        fijar(CADUCA.saturating_sub(Duration::from_secs(60)));
        assert!(!vieja(texto));
        fijar(CADUCA + Duration::from_secs(60));
        assert!(vieja(texto));
        std::fs::File::options()
            .write(true)
            .open(&salida)
            .unwrap()
            .set_modified(SystemTime::now() + Duration::from_hours(2))
            .unwrap();
        assert!(vieja(texto), "una fecha en el futuro no la hace reciente");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn sin_calcular_solo_lo_reciente_o_lo_ocupado() {
        let base = carpeta("responder");
        let tmp = base.to_str().unwrap();
        let prueba = format!("{tmp}/btmp/pruebas-gestor/p");
        std::fs::create_dir_all(format!("{prueba}/datos")).unwrap();
        std::fs::create_dir_all(format!("{tmp}/home")).unwrap();
        let vars = BTreeMap::from([
            ("HOME".to_owned(), format!("{tmp}/home")),
            ("BRIDA_TMP".to_owned(), format!("{tmp}/btmp")),
            ("GESTOR_PRUEBA".to_owned(), prueba.clone()),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos")),
        ]);
        let rutas = RutasBrida::resolver(&Entorno::nuevo(vars, format!("{tmp}/home"))).unwrap();
        let si_vieja = ["--si-vieja".to_owned()];
        let calcula = |argumentos: &[String]| {
            matches!(
                preparar_calculo(&rutas, argumentos),
                Some(Paso::Calcular(_))
            )
        };
        let hecho = |argumentos: &[String]| {
            matches!(preparar_calculo(&rutas, argumentos), Some(Paso::Hecho))
        };
        // Sin resultado, con el cerrojo libre: hay que calcular, y el cerrojo queda suelto.
        assert!(calcula(&si_vieja));
        let cerrojo = rutas.estado("recomendaciones.lock");
        let tomado = Cerrojo::intentar(Path::new(&cerrojo)).unwrap();
        assert!(hecho(&[]), "ya se calcula");
        drop(tomado);
        std::fs::write(rutas.estado("recomendaciones.json"), "{}").unwrap();
        assert!(hecho(&si_vieja), "reciente");
        assert!(calcula(&[]), "sin --si-vieja se calcula");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn cerrojo_tomado_espera_el_plazo() {
        let base = carpeta("cerrojo");
        let ruta = base.join("recomendaciones.lock");
        let tomado = Cerrojo::intentar(&ruta).unwrap();
        let inicio = Instant::now();
        assert!(matches!(tomar(&ruta), Err(Error::CerrojoOcupado { .. })));
        assert!(
            inicio.elapsed() >= PLAZO,
            "reintenta hasta que vence el plazo"
        );
        drop(tomado);
        assert!(tomar(&ruta).is_ok());
        let _ = std::fs::remove_dir_all(base);
    }
}
