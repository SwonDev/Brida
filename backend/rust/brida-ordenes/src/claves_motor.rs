//! La clave de cada motor: nueva en cada arranque y conocida solo por Brida. Es el gemelo de
//! `gestor_modelos/claves_motor.py`, que explica la regla: el motor la recibe por su entorno, nunca en
//! la orden, y vive en un archivo por puerto que solo lee esta cuenta. Al que no la pide en todas sus
//! rutas se la exige `guardia_motor.py`, que lo arranca.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::io::{Read as _, Write as _};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _, OpenOptionsExt as _};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::Duration;

use base64::Engine as _;
use brida_nucleo::motores::catalogo::raiz_backend;
use brida_nucleo::{Entorno, RutasBrida};

/// `VARIABLE`.
pub(crate) const VARIABLE: &str = "BRIDA_CLAVE_MOTOR";
const SIN_RED: [(&str, &str); 2] = [("HF_HUB_OFFLINE", "1"), ("TRANSFORMERS_OFFLINE", "1")];
/// `_CLAVE_PROPIA`: si el catálogo ya fija la clave, manda la persona.
const CLAVE_PROPIA: [&str; 5] = [
    "--api-key",
    "--api-key-file",
    "--api-key-env",
    "--no-auth",
    "--no-api-key",
];

/// `GUARDADOS`: los que arranca `guardia_motor.py`.
const GUARDADOS: [&str; 3] = ["mlx", "mlx-audio", "acestep"];

/// La carpeta de las claves de este proceso.
static CARPETA: OnceLock<Option<PathBuf>> = OnceLock::new();

fn carpeta(rutas: &RutasBrida) -> PathBuf {
    PathBuf::from(rutas.estado("claves-motor"))
}

/// Fija de qué estado se leen las claves en este proceso; sin ella, del de su propio entorno. Solo
/// cuenta la primera vez.
pub(crate) fn instalar(rutas: &RutasBrida) {
    let _ = CARPETA.set(Some(carpeta(rutas)));
}

/// `leer_token(puerto)` con las claves de este proceso.
pub(crate) fn leer(puerto: u16) -> Option<String> {
    let del_entorno = || {
        let entorno = Entorno::del_proceso().ok()?;
        RutasBrida::resolver(&entorno).ok().map(|r| carpeta(&r))
    };
    leer_de(CARPETA.get_or_init(del_entorno).as_deref()?, puerto)
}

/// La línea de la cabecera con la clave del puerto, o nada si no tiene.
pub(crate) fn cabecera(puerto: u16) -> String {
    leer(puerto).map_or_else(String::new, |clave| {
        format!("Authorization: Bearer {clave}\r\n")
    })
}

/// El archivo leído en ASCII con los saltos de línea universales, como mucho 200 caracteres; `None` si
/// no se abre, no es ASCII o está vacío.
fn leer_de(carpeta: &Path, puerto: u16) -> Option<String> {
    let mut bytes = Vec::new();
    // `read(200)` decodifica de golpe el primer bloque del archivo (8192 bytes).
    std::fs::File::open(archivo(carpeta, puerto))
        .ok()?
        .take(8192)
        .read_to_end(&mut bytes)
        .ok()?;
    let texto = String::from_utf8(bytes).ok().filter(|t| t.is_ascii())?;
    let texto = texto.replace("\r\n", "\n").replace('\r', "\n");
    let clave: String = texto.chars().take(200).collect();
    (!clave.is_empty()).then_some(clave)
}

fn archivo(carpeta: &Path, puerto: u16) -> PathBuf {
    carpeta.join(format!("{puerto}.token"))
}

/// `guardar_token(puerto, token)`: falla si otra cuenta podría leerla.
fn guardar(carpeta: &Path, puerto: u16, clave: &str) -> std::io::Result<()> {
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(carpeta)?;
    let ruta = archivo(carpeta, puerto);
    borrar(&ruta)?;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&ruta)?;
    let estado = f.metadata()?;
    // SAFETY: `getuid` no tiene precondiciones.
    if estado.mode() & 0o077 != 0 || estado.uid() != unsafe { libc::getuid() } {
        borrar(&ruta)?;
        return Err(std::io::Error::other(
            "no se puede guardar el token del motor: el volumen deja que otros lo lean",
        ));
    }
    f.write_all(clave.as_bytes())
}

fn borrar(ruta: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(ruta) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// `secrets.token_urlsafe(32).lstrip("-")`.
fn nueva() -> std::io::Result<String> {
    let mut azar = [0_u8; 32];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut azar)?;
    Ok(escribir(azar))
}

/// Un motor que recibe la clave en la orden tomaría por otra opción una que empezara por guion.
fn escribir(azar: [u8; 32]) -> String {
    base64::engine::general_purpose::URL_SAFE_NO_PAD
        .encode(azar)
        .trim_start_matches('-')
        .to_owned()
}

/// `VARIABLES`: de dónde lee su clave cada motor.
fn variable(motor: &str) -> Option<&'static str> {
    Some(match motor {
        "llamacpp" | "llamacpp-prism" => "LLAMA_API_KEY",
        "splash" => "SPLASH_API_KEY",
        "omlx" => "OMLX_API_KEY",
        "mtplx" => "MTPLX_API_KEY",
        "qwegn" => "QWG_API_KEY",
        "mlx-vlm" => "MLX_VLM_SERVER_API_KEY",
        "rapid-mlx" => "RAPID_MLX_API_KEY",
        "strata" => "STRATA_API_KEY",
        "nanoattention" => "NANOATTENTION_API_KEY",
        "acestep" | "megakernel" | "mlx" | "mlx-audio" | "mlx-serve" | "sushi" | "vllm-mlx" => {
            VARIABLE
        }
        _ => return None,
    })
}

/// `_con_guardia(args)`: `python [-P] -m módulo …` o `python guion.py …`, arrancado por la guardia.
fn con_guardia(rutas: &RutasBrida, orden: &mut Vec<String>) {
    let es_opcion = |a: &String| a.starts_with('-') && a != "-m";
    let sitio = 1 + orden.iter().skip(1).take_while(|a| es_opcion(a)).count();
    let guardia = format!("{}/gestor_modelos/guardia_motor.py", raiz_backend(rutas));
    if orden.get(sitio).is_some_and(|a| a == "-m") {
        orden[sitio] = guardia;
    } else {
        orden.insert(sitio.min(orden.len()), guardia);
    }
}

/// `proteger(args, motor, env)`: pone en `entorno` lo que cierra el motor a quien no es Brida, guarda la
/// clave del puerto y añade a la orden las opciones que hagan falta.
pub(crate) fn proteger(
    rutas: &RutasBrida,
    (motor, puerto): (&str, u16),
    orden: &mut Vec<String>,
    entorno: &mut BTreeMap<OsString, OsString>,
) -> std::io::Result<()> {
    // Con el puerto ocupado este motor no llegará a escuchar: la clave que hay es la del que ya contesta.
    let destino = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
    if TcpStream::connect_timeout(&destino, Duration::from_secs(1)).is_ok() {
        return Ok(());
    }
    let carpeta = carpeta(rutas);
    borrar(&archivo(&carpeta, puerto))?;
    let mut poner = |pares: &[(&str, &str)]| {
        for (clave, valor) in pares {
            entorno.insert(clave.into(), valor.into());
        }
    };
    match motor {
        "llamacpp" | "llamacpp-prism" => poner(&[("LLAMA_ARG_CORS_ORIGINS", "localhost")]),
        "mlx" | "mlx-audio" | "mlx-vlm" => poner(&SIN_RED),
        _ => {}
    }
    let propia = |a: &String| CLAVE_PROPIA.contains(&a.split('=').next().unwrap_or_default());
    if orden.iter().any(propia) {
        return Ok(());
    }
    if GUARDADOS.contains(&motor) {
        con_guardia(rutas, orden);
    }
    if let Some(variable) = variable(motor) {
        let clave = nueva()?;
        poner(&[(variable, &clave)]);
        guardar(&carpeta, puerto, &clave)?;
    }
    if matches!(motor, "mlx-serve" | "sushi") {
        orden.extend(["--api-key-env", VARIABLE, "--api-key-strict"].map(str::to_owned));
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;
    use std::os::unix::fs::{DirBuilderExt as _, PermissionsExt as _};
    use std::path::PathBuf;

    use brida_nucleo::motores::catalogo::raiz_backend;
    use brida_nucleo::{Cerrojo, Entorno, RutasBrida};

    use super::{archivo, carpeta, guardar, leer_de, nueva, proteger, variable};

    const ORIGINAL: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../gestor_modelos/claves_motor.py"
    ));

    fn temporal(nombre: &str) -> std::path::PathBuf {
        let ruta =
            std::env::temp_dir().join(format!("brida-claves-{}-{nombre}", std::process::id()));
        let _ = std::fs::remove_dir_all(&ruta);
        std::fs::create_dir_all(&ruta).unwrap();
        ruta
    }

    fn rutas_de(casa: String) -> RutasBrida {
        let variables = BTreeMap::from([
            ("BRIDA_TMP".to_owned(), casa.clone()),
            (
                "GESTOR_PRUEBA".to_owned(),
                format!("{casa}/pruebas-gestor/p"),
            ),
        ]);
        std::fs::create_dir_all(format!("{casa}/pruebas-gestor/p")).unwrap();
        RutasBrida::resolver(&Entorno::nuevo(variables, casa)).unwrap()
    }

    /// Bloque de diez puertos reservado con el mismo cerrojo entre procesos que el backend y las
    /// suites Swift (`bloque-9410.lock`): mientras el `Cerrojo` vive, ningún otro test que respete
    /// el candado elige un puerto de 9410-9419. Se devuelve el primer puerto que se puede enlazar
    /// dentro del bloque, que queda libre al soltar el oyente de la sonda.
    fn reservar_bloque() -> (u16, Cerrojo) {
        let raiz = std::env::var_os("BRIDA_PUERTO_LOCK_DIR")
            .filter(|valor| !valor.is_empty())
            .map_or_else(
                || PathBuf::from("/private/tmp/brida-puertos"),
                PathBuf::from,
            );
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&raiz)
            .unwrap_or_else(|causa| {
                panic!(
                    "no se pudo preparar la carpeta de candados {}: {causa}",
                    raiz.display()
                )
            });
        let cerrojo = Cerrojo::tomar(&raiz.join("bloque-9410.lock"))
            .expect("no se pudo reservar el bloque de puertos 9410-9419");
        let puerto = (9410..9420)
            .rev()
            .find(|puerto| std::net::TcpListener::bind(("127.0.0.1", *puerto)).is_ok())
            .expect("ningún puerto del bloque reservado 9410-9419 está libre");
        (puerto, cerrojo)
    }

    #[test]
    fn las_variables_son_las_del_original() {
        let tabla = ORIGINAL
            .split("\nVARIABLES = {")
            .nth(1)
            .and_then(|t| t.split('}').next())
            .unwrap();
        let mut vistas = 0;
        for par in tabla.split(',').map(str::trim).filter(|p| !p.is_empty()) {
            let (motor, valor) = par.split_once(": ").unwrap();
            let valor = if valor == "VARIABLE" {
                super::VARIABLE
            } else {
                valor.trim_matches('"')
            };
            assert_eq!(variable(motor.trim_matches('"')), Some(valor), "{par}");
            vistas += 1;
        }
        assert_eq!(vistas, 17);
    }

    #[test]
    fn los_guardados_son_los_del_original() {
        let tabla = ORIGINAL
            .split("\nGUARDADOS = frozenset({")
            .nth(1)
            .and_then(|t| t.split('}').next())
            .unwrap();
        let del_original: Vec<&str> = tabla.split(", ").map(|m| m.trim_matches('"')).collect();
        assert_eq!(del_original, super::GUARDADOS);
    }

    #[test]
    fn la_clave_se_guarda_solo_para_esta_cuenta_y_se_lee_como_el_original() {
        let sitio = temporal("lee");
        guardar(&sitio, 1, "abc").unwrap();
        let modo = std::fs::metadata(archivo(&sitio, 1))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(modo & 0o777, 0o600);
        for (puerto, datos) in [
            (2, &b""[..]),
            (3, "\u{f1}".as_bytes()),
            (4, b"a\r\nb\rc"),
            (5, &[b'x'; 300]),
        ] {
            std::fs::write(archivo(&sitio, puerto), datos).unwrap();
        }
        assert_eq!(leer_de(&sitio, 1).as_deref(), Some("abc"));
        assert_eq!(leer_de(&sitio, 2), None);
        assert_eq!(leer_de(&sitio, 3), None);
        assert_eq!(leer_de(&sitio, 4).as_deref(), Some("a\nb\nc"));
        assert_eq!(leer_de(&sitio, 5).map(|t| t.len()), Some(200));
        assert_eq!(leer_de(&sitio, 6), None);
        std::fs::remove_dir_all(&sitio).unwrap();
    }

    #[test]
    fn la_clave_no_empieza_por_guion() {
        let mut azar = [7_u8; 32];
        azar[..3].copy_from_slice(&[0xfb, 0xef, 0xbe]);
        assert!(!super::escribir(azar).starts_with('-'));
        assert_eq!(super::escribir([7; 32]).len(), 43);
    }

    #[test]
    fn cada_arranque_tiene_su_clave_y_no_sale_en_la_orden() {
        let sitio = temporal("protege");
        let casa = sitio.to_str().unwrap().to_owned();
        let rutas = rutas_de(casa);
        let (puerto, _bloque) = reservar_bloque();
        let proteger = |motor: &str, mas: &[&str]| {
            let mut orden = vec!["motor".to_owned()];
            orden.extend(mas.iter().map(|m| (*m).to_owned()));
            let mut entorno = BTreeMap::new();
            super::proteger(&rutas, (motor, puerto), &mut orden, &mut entorno).unwrap();
            (orden, entorno, leer_de(&carpeta(&rutas), puerto))
        };
        let (orden, entorno, primera) = proteger("mlx-serve", &[]);
        assert_eq!(
            orden[1..],
            ["--api-key-env", super::VARIABLE, "--api-key-strict"]
        );
        let primera = primera.unwrap();
        assert_eq!(
            entorno.get(std::ffi::OsStr::new(super::VARIABLE)),
            Some(&primera.clone().into())
        );
        assert_ne!(proteger("mlx-serve", &[]).2, Some(primera));
        assert_eq!(proteger("llamacpp", &["--api-key", "suya"]).2, None);
        let (_, entorno, clave) = proteger("llamacpp-prism", &[]);
        assert!(clave.is_some());
        assert!(entorno.contains_key(std::ffi::OsStr::new("LLAMA_ARG_CORS_ORIGINS")));
        let guardia = format!("{}/gestor_modelos/guardia_motor.py", raiz_backend(&rutas));
        for (motor, orden, protegida) in [
            (
                "mlx-audio",
                &["-P", "-m", "mlx_audio.server", "--port"][..],
                &["-P", &guardia, "mlx_audio.server", "--port"][..],
            ),
            (
                "mlx",
                &["/x/envoltorio.py", "--model", "/m"],
                &[&guardia, "/x/envoltorio.py", "--model", "/m"],
            ),
            (
                "acestep",
                &["/x/api_server.py"],
                &[&guardia, "/x/api_server.py"],
            ),
        ] {
            let (orden, entorno, clave) = proteger(motor, orden);
            assert_eq!(orden[1..], *protegida, "{motor}");
            let la_del_motor = entorno.get(std::ffi::OsStr::new(super::VARIABLE));
            assert_eq!(la_del_motor, clave.map(Into::into).as_ref(), "{motor}");
            assert!(la_del_motor.is_some(), "{motor}");
        }
        std::fs::remove_dir_all(&sitio).unwrap();
    }

    #[test]
    fn un_motor_que_ya_contesta_conserva_su_clave() {
        let sitio = temporal("contesta");
        let casa = sitio.to_str().unwrap().to_owned();
        let rutas = rutas_de(casa);
        let oyente = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let puerto = oyente.local_addr().unwrap().port();
        guardar(&carpeta(&rutas), puerto, "la-suya").unwrap();
        let (mut orden, mut entorno) = (Vec::new(), BTreeMap::new());
        proteger(&rutas, ("llamacpp", puerto), &mut orden, &mut entorno).unwrap();
        assert!(orden.is_empty() && entorno.is_empty());
        assert_eq!(
            leer_de(&carpeta(&rutas), puerto).as_deref(),
            Some("la-suya")
        );
        assert_ne!(nueva().unwrap(), nueva().unwrap());
        std::fs::remove_dir_all(&sitio).unwrap();
    }
}
