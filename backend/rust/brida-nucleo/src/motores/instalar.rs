//! La instalación de motores de gestión «registro» (`instalar` y sus fases de `motores.py`) sobre
//! un [`Contexto`] que reúne lo que el original toma de globales: rutas, red, órdenes externas,
//! la carpeta de cachés de la fase en curso (`_RAIZ_CACHE`) y el aviso de progreso.

use std::collections::BTreeMap;
use std::fmt;
use std::time::Duration;

use serde_json::{Map, Value};

use super::catalogo::resolver;
use super::deteccion::{carpeta, entorno_instalacion, exigir_destino};
use super::error::ErrorMotor;
use super::externo::{Ejecutor, OrdenExterna};
use super::red::Red;
use super::resolucion;
use super::seguimiento;
use super::uzu;
use super::versiones::ENTORNO_PYTHON;
use crate::json_py::verdadero;
use crate::{RutasBrida, posix};

/// Lo que comparte cada paso de una instalación.
pub struct Contexto<'a> {
    /// Rutas de Brida.
    pub rutas: &'a RutasBrida,
    /// Consultas y descargas por red.
    pub red: &'a dyn Red,
    /// Órdenes externas (git, uv, gh, codesign, la ayuda del binario).
    pub ejecutor: &'a dyn Ejecutor,
    /// La carpeta de cachés de la fase en curso (`_RAIZ_CACHE`); `None` fuera de una fase.
    pub raiz_cache: Option<String>,
    /// `al_progreso`: recibe cada paso legible.
    pub al_progreso: Option<&'a dyn Fn(&str)>,
    /// La plataforma contra la que se comprueba `requiere`.
    pub plataforma: &'a Plataforma,
}

/// La plataforma en la que se instala: `platform.mac_ver()[0]` y `platform.machine()`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plataforma {
    /// La versión de macOS (`26.1`).
    pub macos: String,
    /// La arquitectura con el nombre de macOS (`arm64`).
    pub arquitectura: String,
    /// Si están las herramientas de desarrollo de Apple (`rutas.herramientas_desarrollo()`). Sin ellas, `/usr/bin/git`
    /// existe, pero solo abre el diálogo que ofrece instalarlas.
    pub herramientas_apple: bool,
}

/// Programas que en un Mac sin Xcode existen en `/usr/bin`, pero solo abren el diálogo que ofrece
/// instalarlo (`rutas.DE_XCODE`).
pub(super) const DE_XCODE: [&str; 12] = [
    "git",
    "cc",
    "c++",
    "clang",
    "clang++",
    "gcc",
    "g++",
    "make",
    "swift",
    "swiftc",
    "xcrun",
    "xcodebuild",
];

/// `rutas.herramientas_desarrollo()`.
pub(super) fn herramientas_desarrollo() -> bool {
    std::process::Command::new("/usr/bin/xcode-select")
        .arg("-p")
        .stderr(std::process::Stdio::null())
        .output()
        .is_ok_and(|s| {
            s.status.success()
                && std::path::Path::new(String::from_utf8_lossy(&s.stdout).trim()).is_dir()
        })
}

impl Plataforma {
    /// La de este Mac: la versión sale de `SystemVersion.plist`, como en `platform.mac_ver()`, y
    /// vacía si no se puede leer.
    pub fn actual() -> Self {
        let plist = std::fs::read_to_string("/System/Library/CoreServices/SystemVersion.plist")
            .unwrap_or_default();
        let macos = plist
            .split_once("<key>ProductVersion</key>")
            .and_then(|(_, resto)| resto.trim_start().strip_prefix("<string>"))
            .and_then(|resto| resto.split_once("</string>"))
            .map_or_else(String::new, |(version, _)| version.to_owned());
        let arquitectura = match std::env::consts::ARCH {
            "aarch64" => "arm64",
            otra => otra,
        };
        Self {
            macos,
            arquitectura: arquitectura.to_owned(),
            herramientas_apple: herramientas_desarrollo(),
        }
    }
}

impl Contexto<'_> {
    /// Avisa de un paso, si alguien escucha.
    pub fn progreso(&self, paso: &str) {
        if let Some(avisar) = self.al_progreso {
            avisar(paso);
        }
    }
}

impl fmt::Debug for Contexto<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Contexto")
            .field("rutas", &self.rutas)
            .field("raiz_cache", &self.raiz_cache)
            .field("al_progreso", &self.al_progreso.is_some())
            .field("plataforma", &self.plataforma)
            .finish_non_exhaustive()
    }
}

impl Contexto<'_> {
    /// El mismo contexto dentro de una fase cuyas cachés van a `raiz` (`fase_motor`): al soltarlo,
    /// el que lo creó sigue con las suyas, como `_RAIZ_CACHE` al salir del `with`.
    #[must_use]
    pub fn en_fase(&self, raiz: Option<String>) -> Self {
        Self {
            raiz_cache: raiz,
            ..*self
        }
    }

    /// `entorno_instalacion()` con las cachés de la fase en curso.
    ///
    /// # Errors
    ///
    /// Los de [`entorno_instalacion`].
    pub fn entorno(&self) -> Result<BTreeMap<String, String>, ErrorMotor> {
        entorno_instalacion(self.rutas, self.raiz_cache.as_deref())
    }
}

/// `_raiz_fase(ident, catalogo)`: la carpeta de cachés de una fase de `motor instalar` para
/// `ident`, o `None` si no es un motor del registro. Con `catalogo` (una propuesta que aún no está
/// en el registro) se calcula sin tocar el destino; sin él se exige el destino del motor antes.
///
/// # Errors
///
/// `SinMotor` si el destino no es válido.
pub fn raiz_fase(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    catalogo: Option<&Map<String, Value>>,
) -> Result<Option<String>, ErrorMotor> {
    let entrada = catalogo
        .unwrap_or(reg)
        .get(ident)
        .and_then(Value::as_object);
    if entrada
        .and_then(|e| e.get("gestion"))
        .and_then(Value::as_str)
        != Some("registro")
    {
        return Ok(None);
    }
    if catalogo.is_some() {
        let nombre = entrada
            .and_then(|e| e.get("carpeta"))
            .and_then(Value::as_str)
            .filter(|n| !n.is_empty())
            .unwrap_or(ident);
        let dedicado = entrada.and_then(|e| e.get("clase")).and_then(Value::as_str)
            == Some("runtime_dedicado");
        let base = if dedicado {
            rutas.runtimes_dedicados()
        } else {
            rutas.runtimes()
        };
        return Ok(Some(posix::unir(base, &[nombre, ".cache"])));
    }
    exigir_destino(
        rutas,
        reg,
        ident,
        "las cachés de la fase solo van allí; no se escribe en ~",
    )?;
    Ok(Some(posix::unir(&carpeta(rutas, reg, ident)?, &[".cache"])))
}

/// `fase_motor(ident, catalogo=)`: el contexto de una fase de `motor instalar` (proponer,
/// validar, instalar y humo) con las cachés en la carpeta del motor, que se crea con modo 0700.
/// Sin el volumen falla cerrado.
///
/// # Errors
///
/// Los de [`raiz_fase`] y [`ErrorMotor::Sistema`] si no se puede crear la carpeta.
pub fn fase_motor<'a>(
    ctx: &Contexto<'a>,
    reg: &Map<String, Value>,
    ident: &str,
    catalogo: Option<&Map<String, Value>>,
) -> Result<Contexto<'a>, ErrorMotor> {
    let canonico = resolver(reg, ident);
    let raiz = raiz_fase(ctx.rutas, reg, &canonico, catalogo)?;
    if let Some(raiz) = &raiz {
        posix::makedirs(raiz, 0o700)
            .map_err(|e| ErrorMotor::sistema(format!("no se pudo crear {raiz}: {e}")))?;
    }
    Ok(ctx.en_fase(raiz))
}

/// `_uv()`: `uv` sano del manifiesto de dependencias (`base.ejecutable("uv")`), con el humo y la
/// versión mínima de su pieza, igual que en Python; no basta con que esté en el `PATH`.
///
/// # Errors
///
/// `SinMotor` si no hay `uv` sano; [`ErrorMotor::Sistema`] si el manifiesto no se puede leer.
pub fn ruta_uv(rutas: &RutasBrida) -> Result<String, ErrorMotor> {
    resolucion::ejecutable_declarado(rutas, "uv")?
        .ok_or_else(|| ErrorMotor::sin_motor("no encuentro uv para crear el entorno del motor"))
}

/// `_correr(orden, cwd, timeout)`: la orden con el entorno de instalación de la fase; devuelve su
/// salida estándar.
///
/// # Errors
///
/// `SinMotor` si termina con error, con el programa, su primer argumento y la cola de su salida;
/// [`ErrorMotor::Sistema`] si no se pudo lanzar o se agotó el plazo (en el original no es de
/// dominio).
pub fn correr(
    ctx: &Contexto<'_>,
    argv: Vec<String>,
    cwd: Option<&str>,
    plazo: Duration,
) -> Result<String, ErrorMotor> {
    let mut orden = OrdenExterna::new(argv, plazo).con_entorno(ctx.entorno()?);
    if let Some(cwd) = cwd {
        orden = orden.en(cwd);
    }
    let salida = ctx.ejecutor.ejecutar(&orden).map_err(|f| f.como_error())?;
    if salida.bien() {
        return Ok(salida.stdout);
    }
    let programa = orden
        .argv
        .first()
        .map_or("", |p| p.rsplit('/').next().unwrap_or(p));
    let primero = orden.argv.get(1).map_or("", String::as_str);
    Err(ErrorMotor::sin_motor(format!(
        "{programa} {primero} falló: {}",
        salida.cola(300)
    )))
}

/// `_exigir_firma(m, ejecutable)`: con `origen.equipo`, el binario descargado tiene que llevar una
/// firma Developer ID íntegra de ese equipo. Se comprueba antes de ejecutarlo por primera vez.
///
/// # Errors
///
/// `SinMotor` si la firma no es de ese equipo; [`ErrorMotor::Sistema`] si `codesign` no se pudo
/// lanzar o no respondió.
pub fn exigir_firma(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    ejecutable: &str,
) -> Result<(), ErrorMotor> {
    let Some(equipo) = origen_de(m)
        .get("equipo")
        .and_then(Value::as_str)
        .filter(|e| !e.is_empty())
    else {
        return Ok(());
    };
    let requisito = format!("anchor apple generic and certificate leaf[subject.OU] = \"{equipo}\"");
    let orden = OrdenExterna::new(
        vec![
            "/usr/bin/codesign".to_owned(),
            "--verify".to_owned(),
            "--strict".to_owned(),
            format!("-R={requisito}"),
            ejecutable.to_owned(),
        ],
        Duration::from_secs(120),
    );
    let salida = ctx.ejecutor.ejecutar(&orden).map_err(|f| f.como_error())?;
    if salida.bien() {
        return Ok(());
    }
    Err(ErrorMotor::sin_motor(format!(
        "{}: la firma del binario no es del equipo {equipo}; no se ejecuta",
        texto_de(m, "nombre")
    )))
}

/// `_ayuda(m, etapa, ejecutable)`: `--help` (u `origen.ayuda`) responde con `origen.espera_ayuda`.
/// En los entornos Python la orden puede ser una lista (`main.py --help`) relativa a la etapa y
/// lleva el entorno de instalación; uzu va además encerrado, porque si no escribe en el HOME real.
///
/// # Errors
///
/// `SinMotor` si la salida no trae lo esperado; [`ErrorMotor::Sistema`] si no se pudo lanzar, no
/// respondió o falta el almacenamiento de uzu.
pub fn ayuda(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    etapa: &str,
    ejecutable: &str,
) -> Result<(), ErrorMotor> {
    let origen = origen_de(m);
    let argumentos: Vec<String> = match origen.get("ayuda") {
        None => vec!["--help".to_owned()],
        Some(Value::Array(lista)) => lista
            .iter()
            .map(|a| {
                let a = a.as_str().unwrap_or_default();
                if es_guion_python(a) {
                    posix::unir(etapa, &[a])
                } else {
                    a.to_owned()
                }
            })
            .collect(),
        Some(otro) => vec![otro.as_str().unwrap_or_default().to_owned()],
    };
    let mut argv = vec![ejecutable.to_owned()];
    argv.extend(argumentos);
    if m.get("humo").and_then(Value::as_str) == Some("uzu") {
        argv = uzu::encerrado(&uzu::entorno_servidor(ctx.rutas, None)?, &argv);
    }
    let mut peticion = OrdenExterna::new(argv, Duration::from_secs(300)).en(etapa);
    if es_entorno_python(origen) {
        peticion = peticion.con_entorno(ctx.entorno()?);
    }
    let salida = ctx
        .ejecutor
        .ejecutar(&peticion)
        .map_err(|f| f.como_error())?;
    let espera = origen
        .get("espera_ayuda")
        .and_then(Value::as_str)
        .unwrap_or("");
    if format!("{}{}", salida.stdout, salida.stderr).contains(espera) {
        return Ok(());
    }
    Err(ErrorMotor::sin_motor(format!(
        "{} no arranca ({})",
        texto_de(m, "binario"),
        salida.cola(200)
    )))
}

/// `a.endswith(".py")`: como en el original, distingue mayúsculas (`MAIN.PY` no es un guion).
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "paridad con str.endswith del original"
)]
fn es_guion_python(a: &str) -> bool {
    a.ends_with(".py")
}

/// `origen.tipo in ENTORNO_PYTHON or origen.formato == "rueda"`: el motor es un entorno de Python.
pub(crate) fn es_entorno_python(origen: &Map<String, Value>) -> bool {
    origen
        .get("tipo")
        .and_then(Value::as_str)
        .is_some_and(|t| ENTORNO_PYTHON.contains(&t))
        || origen.get("formato").and_then(Value::as_str) == Some("rueda")
}

/// `lleva_entorno(origen)`: su carpeta lleva un entorno de Python resuelto al instalar, porque el
/// motor es un proyecto de Python o un programa con un servidor de Python (`origen.servidor`).
pub(crate) fn lleva_entorno(origen: &Map<String, Value>) -> bool {
    !seguimiento::se_compila(origen)
        && (es_entorno_python(origen) || verdadero(origen.get("servidor")))
}

pub(crate) fn origen_de(m: &Map<String, Value>) -> &Map<String, Value> {
    static VACIO: std::sync::OnceLock<Map<String, Value>> = std::sync::OnceLock::new();
    m.get("origen")
        .and_then(Value::as_object)
        .unwrap_or_else(|| VACIO.get_or_init(Map::new))
}

pub(crate) fn texto_de<'m>(m: &'m Map<String, Value>, clave: &str) -> &'m str {
    m.get(clave).and_then(Value::as_str).unwrap_or("")
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::{Path, PathBuf};

    use serde_json::{Value, json};

    use super::*;
    use crate::Entorno;
    use crate::apoyo_pruebas::TempDir;

    const VERSION_MINIMA: &str = "2.0.0";
    const SIN_UV: &str = "no encuentro uv para crear el entorno del motor";

    fn rutas_con_manifiesto(tmp: &Path, pieza: &Value) -> RutasBrida {
        rutas_con_manifiesto_y_path(tmp, pieza, None)
    }

    /// `path` es una carpeta del HOME de prueba que se pone en el PATH: con la de los binarios falsos,
    /// una búsqueda sin humo encontraría el `uv` que la prueba espera ver rechazado.
    fn rutas_con_manifiesto_y_path(tmp: &Path, pieza: &Value, path: Option<&str>) -> RutasBrida {
        let backend = tmp.join("backend");
        let gestor = backend.join("gestor_modelos");
        std::fs::create_dir_all(&gestor).expect("crear backend");
        let manifiesto = json!({
            "version_contrato": 1,
            "ejecutables_declarados": [pieza["id"]],
            "componentes": [pieza],
        });
        std::fs::write(
            gestor.join("base_dependencias.json"),
            manifiesto.to_string(),
        )
        .expect("escribir manifiesto");
        let home = tmp.join("home");
        let btmp = tmp.join("btmp");
        let prueba = btmp.join("pruebas-gestor").join("p");
        let nvme = prueba.join("datos");
        std::fs::create_dir_all(&home).expect("crear home");
        std::fs::create_dir_all(&nvme).expect("crear nvme");
        let texto = |r: &Path| r.to_string_lossy().into_owned();
        let mut vars = BTreeMap::from([
            ("HOME".to_owned(), texto(&home)),
            ("BRIDA_TMP".to_owned(), texto(&btmp)),
            ("GESTOR_PRUEBA".to_owned(), texto(&prueba)),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), texto(&nvme)),
        ]);
        if let Some(carpeta) = path {
            vars.insert("PATH".to_owned(), texto(&home.join(carpeta)));
        }
        let entorno = Entorno::nuevo(vars, texto(&home)).con_backend(texto(&backend));
        RutasBrida::resolver(&entorno).expect("rutas de prueba")
    }

    fn pieza(ident: &str, actualizacion: &Value) -> Value {
        json!({
            "id": ident,
            "version_minima": VERSION_MINIMA,
            "version_fijada": VERSION_MINIMA,
            "humo": {"tipo": "version", "argumentos": ["--version"]},
            "actualizacion": actualizacion,
            "instalable_propia": true,
            "opcional": true,
        })
    }

    fn escribir_binario(home: &str, nombre: &str, cuerpo: &str) -> PathBuf {
        let dir = Path::new(home).join(".local/bin");
        std::fs::create_dir_all(&dir).expect("crear .local/bin");
        let ruta = dir.join(nombre);
        std::fs::write(&ruta, cuerpo).expect("escribir binario falso");
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755))
            .expect("dar permiso de ejecución");
        ruta
    }

    fn guion_que_dice(salida: &str) -> String {
        format!("#!/bin/sh\nprintf '%s\\n' '{salida}'\n")
    }

    /// Una fuente de actualización que no es oficial: `request` la descarta sin tocar la red.
    fn fuente_sin_red() -> Value {
        json!({
            "tipo": "github",
            "version_url": "https://ejemplo.invalid/uv/releases/latest",
            "ecosistema": "GIT",
            "paquete": "https://ejemplo.invalid/uv.git",
            "version_tag_prefix": "",
        })
    }

    #[test]
    fn ruta_uv_acepta_la_copia_sana_del_manifiesto() {
        let tmp = TempDir::nuevo("ruta-uv-sana");
        let rutas = rutas_con_manifiesto(&tmp.ruta, &pieza("uv", &Value::Null));
        let uv = escribir_binario(rutas.home(), "uv", &guion_que_dice("uv 2.0.0"));
        assert_eq!(ruta_uv(&rutas), Ok(uv.to_string_lossy().into_owned()));
    }

    fn escribir_en(carpeta: &Path, nombre: &str, cuerpo: &str) -> String {
        std::fs::create_dir_all(carpeta).expect("crear carpeta");
        let ruta = carpeta.join(nombre);
        std::fs::write(&ruta, cuerpo).expect("escribir binario falso");
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755))
            .expect("dar permiso de ejecución");
        ruta.to_string_lossy().into_owned()
    }

    #[test]
    fn el_uv_de_la_app_va_delante_y_el_del_almacen_detras() {
        let tmp = TempDir::nuevo("ruta-uv-orden");
        let rutas =
            rutas_con_manifiesto_y_path(&tmp.ruta, &pieza("uv", &Value::Null), Some(".local/bin"));
        let almacen = Path::new(rutas.runtimes()).join("uv/actual");
        let del_almacen = escribir_en(&almacen, "uv", &guion_que_dice("uv 2.0.3"));
        assert_eq!(ruta_uv(&rutas), Ok(del_almacen));
        let del_usuario = escribir_binario(rutas.home(), "uv", &guion_que_dice("uv 2.0.2"));
        assert_eq!(
            ruta_uv(&rutas),
            Ok(del_usuario.to_string_lossy().into_owned())
        );
        let app = std::fs::canonicalize(&tmp.ruta)
            .expect("ruta real")
            .join("herramientas");
        let de_la_app = escribir_en(&app, "uv", &guion_que_dice("uv 2.0.1"));
        assert_eq!(ruta_uv(&rutas), Ok(de_la_app));
    }

    #[test]
    fn python_gestionado_instala_el_interprete_solo_si_falta() {
        let tmp = TempDir::nuevo("python-gestionado");
        let rutas = rutas_con_manifiesto(&tmp.ruta, &pieza("uv", &Value::Null));
        // Un uv de prueba: `find` solo responde cuando `install` ya dejó el Python en el almacén.
        escribir_binario(
            rutas.home(),
            "uv",
            r#"#!/bin/sh
[ "$1" = --version ] && { echo "uv 2.0.0"; exit 0; }
[ "$UV_PYTHON_PREFERENCE" = only-managed ] || exit 9
echo "$2" >> "$HOME/ordenes"
p="$UV_PYTHON_INSTALL_DIR/python3.12"
case "$2" in
  find) [ -f "$p" ] && echo "$p" ;;
  install) mkdir -p "$UV_PYTHON_INSTALL_DIR" && : > "$p" ;;
esac
"#,
        );
        let plataforma = Plataforma::actual();
        let ctx = Contexto {
            rutas: &rutas,
            red: &crate::motores::red::RedReal,
            ejecutor: &crate::motores::externo::EjecutorReal,
            raiz_cache: None,
            al_progreso: None,
            plataforma: &plataforma,
        };
        let esperado = format!("{}/uv-python/python3.12", rutas.runtimes());
        for _ in 0..2 {
            assert_eq!(
                crate::motores::entorno_python::python_gestionado(&ctx, "3.12"),
                Ok(esperado.clone())
            );
        }
        let ordenes = std::fs::read_to_string(Path::new(rutas.home()).join("ordenes"));
        assert_eq!(ordenes.ok().as_deref(), Some("find\ninstall\nfind\nfind\n"));
    }

    #[test]
    fn ruta_uv_rechaza_sin_respuesta_con_el_error_de_python() {
        let tmp = TempDir::nuevo("ruta-uv-muda");
        let rutas = rutas_con_manifiesto_y_path(
            &tmp.ruta,
            &pieza("uv", &fuente_sin_red()),
            Some(".local/bin"),
        );
        escribir_binario(rutas.home(), "uv", "#!/bin/sh\nexit 0\n");
        let error = ruta_uv(&rutas).expect_err("un uv que no contesta al humo no vale");
        assert_eq!(error, ErrorMotor::sin_motor(SIN_UV));
    }

    #[test]
    fn ruta_uv_rechaza_version_preliminar() {
        let tmp = TempDir::nuevo("ruta-uv-preliminar");
        let rutas = rutas_con_manifiesto_y_path(
            &tmp.ruta,
            &pieza("uv", &fuente_sin_red()),
            Some(".local/bin"),
        );
        escribir_binario(rutas.home(), "uv", &guion_que_dice("uv 2.0.0rc1"));
        let error = ruta_uv(&rutas).expect_err("una versión preliminar no confirma el humo");
        assert_eq!(error, ErrorMotor::sin_motor(SIN_UV));
    }

    #[test]
    fn ruta_uv_respeta_la_version_minima_sin_fuente_de_actualizacion() {
        let tmp = TempDir::nuevo("ruta-uv-minima");
        let rutas =
            rutas_con_manifiesto_y_path(&tmp.ruta, &pieza("uv", &Value::Null), Some(".local/bin"));
        escribir_binario(rutas.home(), "uv", &guion_que_dice("uv 1.9.9"));
        let error = ruta_uv(&rutas).expect_err("una versión bajo la mínima no vale");
        assert_eq!(error, ErrorMotor::sin_motor(SIN_UV));
    }

    #[test]
    fn ruta_uv_acepta_version_anterior_con_fuente_de_actualizacion() {
        let tmp = TempDir::nuevo("ruta-uv-anterior");
        let rutas = rutas_con_manifiesto(&tmp.ruta, &pieza("uv", &fuente_sin_red()));
        let uv = escribir_binario(rutas.home(), "uv", &guion_que_dice("uv 1.9.9"));
        assert_eq!(
            ruta_uv(&rutas),
            Ok(uv.to_string_lossy().into_owned()),
            "como en Python, con fuente de actualización se acepta una versión anterior"
        );
    }

    #[test]
    fn ruta_uvx_usa_la_resolucion_del_manifiesto() {
        let tmp = TempDir::nuevo("ruta-uvx");
        let rutas = rutas_con_manifiesto(&tmp.ruta, &pieza("uvx", &fuente_sin_red()));
        escribir_binario(rutas.home(), "uvx", "#!/bin/sh\nexit 0\n");
        let error = crate::motores::paquete::ruta_uvx(&rutas).expect_err("un uvx mudo no vale");
        assert_eq!(
            error,
            ErrorMotor::sin_motor(
                "no encuentro uvx para verificar la atestación PEP 740 de la rueda"
            )
        );
        let uvx = escribir_binario(rutas.home(), "uvx", &guion_que_dice("uvx 2.0.0"));
        assert_eq!(crate::motores::paquete::ruta_uvx(&rutas), Ok(uvx));
    }
}
