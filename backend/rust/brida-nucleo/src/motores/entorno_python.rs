//! Un motor que es un proyecto de Python (`_instalar_entorno` y `_compilar_sdist` de
//! `motores.py`) se instala en un entorno propio y reubicable dentro de la etapa.
//!
//! El código sale de una etiqueta o un commit de GitHub, de una rueda de una release de GitHub
//! o de una rueda de `PyPI`. Las dependencias salen de un lock con hashes: el que fija el
//! registro (`origen.lock_referencia`), el `uv.lock` del propio repo (`origen.lock`) o uno que se
//! resuelve con un corte de fecha fijo. Se instala con `--require-hashes` y solo ruedas, salvo
//! una rueda de GitHub, cuyas dependencias por git se validan aparte con
//! [`comprobar_lock_rueda`].

use std::path::Path;
use std::sync::OnceLock;
use std::time::Duration;

use regex::Regex;
use serde_json::{Map, Value};

use super::codigo::descargar_codigo;
use super::compilar_regex;
use super::error::ErrorMotor;
use super::instalacion::digest_esperado_pypi;
use super::instalar::{Contexto, correr, ruta_uv};
use super::paquete::{descargar, sdist_python_puro, sha256_hex, verificar_atestacion_pypi};
use super::red::Red;
use super::seguimiento;
use super::versiones::{
    attestacion_pep740_esperada, casa_nombre_seguro, comprobar_lock_rueda, conjunto_probado,
    leer_lock, lock_cumple_requisitos, lock_del_registro, prefijo_etiqueta, requisitos_lista,
    requisitos_pypi, sdist_permitidos,
};
use crate::{json_py, posix};

/// `PYTHON_ENTORNOS`: el Python de los entornos cuando el registro no fija otro. Lo trae uv a la carpeta del motor.
pub const PYTHON_ENTORNOS: &str = "3.12";

fn re_corte() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z"))
}

fn re_rueda_pura() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"-(py3|py2\.py3|py3\d*)-none-any\.whl$"))
}

fn re_linea_de_paquete() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[A-Za-z0-9]"))
}

fn texto<'v>(mapa: &'v Map<String, Value>, clave: &str) -> &'v str {
    mapa.get(clave).and_then(Value::as_str).unwrap_or("")
}

/// `str(valor)` de Python para lo que el registro guarda como texto (`None` se escribe «None»).
fn como_py(valor: Option<&Value>) -> String {
    match valor {
        None | Some(Value::Null) => "None".to_owned(),
        Some(Value::String(s)) => s.clone(),
        Some(otro) => otro.to_string(),
    }
}

fn primeros(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}

fn sistema(e: &std::io::Error) -> ErrorMotor {
    ErrorMotor::sistema(format!("[Errno] {e}"))
}

fn escribir(ruta: &str, contenido: &str) -> Result<(), ErrorMotor> {
    std::fs::write(ruta, contenido).map_err(|e| sistema(&e))
}

fn leer(ruta: &str) -> Result<String, ErrorMotor> {
    std::fs::read_to_string(ruta).map_err(|e| sistema(&e))
}

/// `os.makedirs(ruta)` sin `exist_ok`: falla si ya existe.
fn crear_carpetas(ruta: &str) -> Result<(), ErrorMotor> {
    if posix::existe_sin_seguir(ruta) {
        return Err(ErrorMotor::sistema(format!(
            "[Errno 17] File exists: '{ruta}'"
        )));
    }
    std::fs::create_dir_all(ruta).map_err(|e| sistema(&e))
}

/// `git` sin ayudante de credenciales ni avisos de HEAD suelto.
const GIT_SIN_CREDENCIALES: [&str; 5] = [
    "git",
    "-c",
    "credential.helper=",
    "-c",
    "advice.detachedHead=false",
];

/// `nombre.endswith(".whl")`, que en el original distingue mayúsculas.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "paridad con str.endswith del original"
)]
fn es_whl(nombre: &str) -> bool {
    nombre.ends_with(".whl")
}

fn cadenas(partes: &[&str]) -> Vec<String> {
    partes.iter().map(|p| (*p).to_owned()).collect()
}

/// `python_gestionado(serie)`: ruta del Python `serie` del almacén de Brida, para lo que no crea su entorno con uv; lo
/// instala si falta.
///
/// # Errors
///
/// `SinMotor` si no hay uv o no se pudo instalar; [`ErrorMotor::Sistema`] si uv no se pudo lanzar o no respondió.
pub fn python_gestionado(ctx: &Contexto<'_>, serie: &str) -> Result<String, ErrorMotor> {
    let uv = ruta_uv(ctx.rutas)?;
    let buscar = || {
        let orden = cadenas(&[&uv, "python", "find", "--no-project", serie]);
        correr(ctx, orden, None, Duration::from_mins(1)).map(|salida| salida.trim().to_owned())
    };
    match buscar() {
        Err(ErrorMotor::SinMotor(_)) => {
            let instalar = cadenas(&[&uv, "python", "install", "--quiet", "--no-bin", serie]);
            correr(ctx, instalar, None, Duration::from_mins(15))?;
            buscar()
        }
        otro => otro,
    }
}

/// De dónde sale el código y qué se resuelve: la carpeta del código (para exportar su lock) y el
/// archivo de requisitos, si lo hay.
struct Fuente {
    codigo: String,
    requisitos: Option<String>,
}

/// Lo que comparten los pasos de una instalación de entorno.
struct Paso<'c, 'a> {
    ctx: &'c Contexto<'a>,
    m: &'c Map<String, Value>,
    origen: &'c Map<String, Value>,
    info: &'c Map<String, Value>,
    etapa: &'c str,
}

impl Paso<'_, '_> {
    fn nombre(&self) -> &str {
        texto(self.m, "nombre")
    }

    fn version(&self) -> &str {
        texto(self.info, "version")
    }

    fn git(&self, argv: &[&str], plazo: u64) -> Result<String, ErrorMotor> {
        correr(self.ctx, cadenas(argv), None, Duration::from_secs(plazo))
    }

    /// El código de la etiqueta o del commit fijado, comprobado, con su archivo de requisitos.
    fn clonar(&self) -> Result<Fuente, ErrorMotor> {
        let carpeta = self
            .origen
            .get("carpeta")
            .and_then(Value::as_str)
            .filter(|c| !c.is_empty())
            .unwrap_or_else(|| self.nombre());
        let codigo = posix::unir(self.etapa, &[carpeta]);
        if self.ctx.plataforma.herramientas_apple {
            self.clonar_con_git(&codigo)?;
        } else {
            self.descargar_sin_git(&codigo)?;
        }
        let requisitos = self.requisitos_del_codigo(&codigo)?;
        Ok(Fuente { codigo, requisitos })
    }

    /// El archivo del commit. Con un commit fijado el registro trae también su árbol: el código queda atado a lo que se
    /// revisó.
    fn descargar_sin_git(&self, codigo: &str) -> Result<(), ErrorMotor> {
        self.ctx.progreso(&format!(
            "descargando {} {} (archivo del commit)",
            self.nombre(),
            self.version()
        ));
        let fijado =
            (texto(self.origen, "tipo") == "github-commit").then(|| texto(self.origen, "arbol"));
        descargar_codigo(
            self.ctx.red,
            texto(self.origen, "repo"),
            &texto(self.info, "commit").to_lowercase(),
            Path::new(codigo),
            fijado,
        )
    }

    /// El clon de la etiqueta o el commit fijado, comprobado contra el commit del canal.
    fn clonar_con_git(&self, codigo: &str) -> Result<(), ErrorMotor> {
        self.traer_codigo(codigo)?;
        self.ctx.progreso("verificando el commit de la etiqueta");
        let real = self
            .git(&["git", "-C", codigo, "rev-parse", "HEAD"], 1800)?
            .trim()
            .to_lowercase();
        let esperado = self
            .info
            .get("commit")
            .and_then(Value::as_str)
            .unwrap_or("");
        if real != esperado.to_lowercase() {
            return Err(ErrorMotor::sin_motor(format!(
                "el commit clonado ({}) no es el de la etiqueta ({}); no se instala",
                primeros(&real, 12),
                primeros(&como_py(self.info.get("commit")), 12)
            )));
        }
        Ok(())
    }

    /// Clona la etiqueta (`github-tag`) o trae el commit fijado por su sha (`github-commit`).
    fn traer_codigo(&self, codigo: &str) -> Result<(), ErrorMotor> {
        let url = format!("https://github.com/{}.git", texto(self.origen, "repo"));
        if texto(self.origen, "tipo") == "github-tag" {
            self.ctx.progreso(&format!(
                "descargando {} {} (clon de la etiqueta)",
                self.nombre(),
                self.version()
            ));
            let etiqueta = format!("{}{}", prefijo_etiqueta(self.origen), self.version());
            let clon = [
                "clone",
                "--quiet",
                "--depth",
                "1",
                "--branch",
                &etiqueta,
                "--single-branch",
                &url,
                codigo,
            ];
            self.git(&[&GIT_SIN_CREDENCIALES[..], &clon].concat(), 900)?;
            return Ok(());
        }
        self.ctx.progreso(&format!(
            "descargando {} {} (commit fijado)",
            self.nombre(),
            self.version()
        ));
        let commit = self
            .info
            .get("commit")
            .and_then(Value::as_str)
            .unwrap_or("");
        let git = [&GIT_SIN_CREDENCIALES[..], &["-C", codigo]].concat();
        crear_carpetas(codigo)?;
        self.git(
            &["git", "-c", "credential.helper=", "init", "--quiet", codigo],
            60,
        )?;
        let traer = ["fetch", "--quiet", "--depth", "1", &url, commit];
        self.git(&[&git[..], &traer].concat(), 900)?;
        let fijar = ["checkout", "--quiet", "--detach", "FETCH_HEAD"];
        self.git(&[&git[..], &fijar].concat(), 300)?;
        Ok(())
    }

    /// Los requisitos de un código clonado: ninguno si trae su `uv.lock`, la lista fijada
    /// del registro o el archivo de requisitos del repo.
    fn requisitos_del_codigo(&self, codigo: &str) -> Result<Option<String>, ErrorMotor> {
        let lock_repo = texto(self.origen, "lock");
        if !lock_repo.is_empty() {
            if !casa_nombre_seguro(lock_repo) || lock_repo.contains("..") {
                return Err(ErrorMotor::sin_motor("lock no válido en el registro"));
            }
            if !posix::es_archivo(&posix::unir(codigo, &[lock_repo])) {
                return Err(ErrorMotor::sin_motor(format!(
                    "la etiqueta no trae {lock_repo}"
                )));
            }
            return Ok(None);
        }
        if tiene_lista(self.origen) {
            return self.requisitos_in(&requisitos_lista(self.m)?).map(Some);
        }
        let archivo = self
            .origen
            .get("requisitos")
            .and_then(Value::as_str)
            .filter(|r| !r.is_empty())
            .unwrap_or("requirements.txt");
        let requisitos = posix::unir(codigo, &[archivo]);
        if !posix::es_archivo(&requisitos) {
            return Err(ErrorMotor::sin_motor(format!(
                "la etiqueta no trae {archivo}"
            )));
        }
        Ok(Some(requisitos))
    }

    /// Escribe `requisitos.in` en la etapa, una línea por requisito.
    fn requisitos_in(&self, lineas: &[String]) -> Result<String, ErrorMotor> {
        let ruta = posix::unir(self.etapa, &["requisitos.in"]);
        let contenido = lineas.iter().fold(String::new(), |mut c, l| {
            c.push_str(l);
            c.push('\n');
            c
        });
        escribir(&ruta, &contenido)?;
        Ok(ruta)
    }

    /// Descarga la rueda del motor a `etapa/rueda/<asset>` contra `sha256`.
    fn bajar_rueda(&self, sha256: Option<&str>) -> Result<String, ErrorMotor> {
        let carpeta = posix::unir(self.etapa, &["rueda"]);
        crear_carpetas(&carpeta)?;
        let rueda = posix::unir(&carpeta, &[texto(self.info, "asset")]);
        let tam = self.info.get("tam").and_then(Value::as_u64).unwrap_or(0);
        descargar(
            self.ctx.red,
            texto(self.info, "url"),
            Path::new(&rueda),
            sha256,
            tam,
        )?;
        self.ctx.progreso("comprobando la huella del paquete");
        Ok(rueda)
    }

    /// Una rueda publicada en la release de GitHub (oMLX), verificada por el digest de la
    /// release; entra al lock como ruta local.
    fn rueda_github(&self) -> Result<Fuente, ErrorMotor> {
        if texto(self.origen, "tipo") != "github-release" || !es_whl(texto(self.info, "asset")) {
            return Err(ErrorMotor::sin_motor(
                "una rueda de entorno solo se admite como asset .whl de una release de GitHub",
            ));
        }
        self.ctx.progreso(&format!(
            "descargando {} {} (rueda de la release)",
            self.nombre(),
            self.version()
        ));
        let rueda = self.bajar_rueda(self.info.get("sha256").and_then(Value::as_str))?;
        Ok(Fuente {
            codigo: String::new(),
            requisitos: Some(self.requisitos_in(&[rueda])?),
        })
    }

    /// La rueda de `PyPI` del motor, contra el digest fijado o publicado y con su atestación.
    fn rueda_pypi(&self) -> Result<Fuente, ErrorMotor> {
        let esperado = digest_esperado_pypi(self.m, self.origen, self.info)?;
        attestacion_pep740_esperada(self.origen, self.nombre())?;
        self.ctx.progreso(&format!(
            "descargando {} {} (rueda de PyPI)",
            self.nombre(),
            self.version()
        ));
        let rueda = self.bajar_rueda(Some(&esperado))?;
        verificar_atestacion_pypi(self.ctx, self.m, self.origen, Path::new(&rueda))?;
        Ok(Fuente {
            codigo: String::new(),
            requisitos: Some(self.requisitos_in(&requisitos_pypi(self.m, self.version())?)?),
        })
    }

    /// `uv pip install` del lock en el entorno, y fuera la rueda ya instalada.
    fn instalar_lock(
        &self,
        uv: &str,
        marcas: &[&str],
        enlaces: &[String],
        venv_python: &str,
        lock: &str,
    ) -> Result<(), ErrorMotor> {
        let mut argv = cadenas(&[uv, "pip", "install", "--quiet"]);
        argv.extend(cadenas(marcas));
        // El lock ya está completo, y uv rechazaría lo que el motor no admite.
        if corregidos(self.origen).is_some() {
            argv.push("--no-deps".to_owned());
        }
        argv.extend(enlaces.iter().cloned());
        argv.extend(cadenas(&["--python", venv_python, "-r", lock]));
        correr(self.ctx, argv, None, Duration::from_hours(1))?;
        if texto(self.origen, "tipo") == "pypi" || es_rueda(self.origen) {
            let _ = std::fs::remove_dir_all(posix::unir(self.etapa, &["rueda"]));
        }
        Ok(())
    }
}

/// `corregidos`: dependencias con avisos que el motor aún no deja subir y que se han probado con él.
fn corregidos(origen: &Map<String, Value>) -> Option<Vec<&str>> {
    let lista = origen.get("corregidos").and_then(Value::as_array)?;
    (!lista.is_empty()).then(|| lista.iter().filter_map(Value::as_str).collect())
}

fn es_rueda(origen: &Map<String, Value>) -> bool {
    texto(origen, "formato") == "rueda"
}

/// `origen.get("requisitos_lista")` es verdadero en Python.
fn tiene_lista(origen: &Map<String, Value>) -> bool {
    origen
        .get("requisitos_lista")
        .and_then(Value::as_array)
        .is_some_and(|l| !l.is_empty())
}

/// El bloque de `paquete==version` en un lock de `uv pip compile`: su línea y las que la siguen
/// hasta la próxima que empieza sin espacio (`(?ms)^paquete==version\b.*?(?=^\S|\Z)`).
fn bloque_del_paquete<'t>(lock: &'t str, paquete: &str, version: &str) -> Option<&'t str> {
    let cabeza = format!("{paquete}=={version}");
    let mut inicio = None;
    let mut fin = lock.len();
    let mut posicion = 0;
    for linea in lock.split_inclusive('\n') {
        if let Some(i) = inicio {
            if linea.chars().next().is_some_and(|c| !c.is_whitespace()) && posicion > i {
                fin = posicion;
                break;
            }
        } else if let Some(resto) = linea.strip_prefix(&cabeza) {
            let limite = resto
                .chars()
                .next()
                .is_none_or(|c| !(c.is_alphanumeric() || c == '_'));
            let palabra_final = cabeza
                .chars()
                .last()
                .is_some_and(|c| c.is_alphanumeric() || c == '_');
            if limite == palabra_final {
                inicio = Some(posicion);
            }
        }
        posicion += linea.len();
    }
    inicio.map(|i| &lock[i..fin])
}

fn contar_paquetes(lock: &str) -> usize {
    lock.lines()
        .filter(|l| re_linea_de_paquete().is_match(l))
        .count()
}

/// `_compilar_sdist`: baja, comprueba y compila a rueda los `sdist_permitidos`. Devuelve las
/// opciones `--find-links` para el lock y la instalación, y lo compilado.
fn compilar_sdist(
    paso: &Paso<'_, '_>,
    python: &str,
    corte: &str,
    uv: &str,
) -> Result<(Vec<String>, Vec<Value>), ErrorMotor> {
    let permitidos = sdist_permitidos(paso.m)?;
    if permitidos.is_empty() {
        return Ok((Vec::new(), Vec::new()));
    }
    let carpeta = posix::unir(paso.etapa, &["sdist"]);
    let ruedas = posix::unir(paso.etapa, &["ruedas-locales"]);
    std::fs::create_dir_all(&carpeta).map_err(|e| sistema(&e))?;
    std::fs::create_dir_all(&ruedas).map_err(|e| sistema(&e))?;
    let mut hechos = Vec::new();
    for p in permitidos {
        let (paquete, version) = (texto(&p, "paquete"), texto(&p, "version"));
        let sha = texto(&p, "sha256");
        paso.ctx.progreso(&format!(
            "compilando {paquete} {version} desde su sdist verificado"
        ));
        let datos = paso
            .ctx
            .red
            .get_json(&format!("https://pypi.org/pypi/{paquete}/{version}/json"))?;
        let elegido = datos
            .get("urls")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(Value::as_object)
            .find(|x| {
                x.get("packagetype").and_then(Value::as_str) == Some("sdist")
                    && !json_py::verdadero(x.get("yanked"))
                    && x.get("digests")
                        .and_then(|d| d.get("sha256"))
                        .and_then(Value::as_str)
                        .is_some_and(|d| d.to_lowercase() == sha)
                    && texto(x, "url").starts_with("https://files.pythonhosted.org/packages/")
            });
        let Some(f) = elegido.filter(|f| casa_nombre_seguro(texto(f, "filename"))) else {
            return Err(ErrorMotor::sin_motor(format!(
                "{paquete} {version}: PyPI no publica un sdist con el sha256 del registro"
            )));
        };
        let ruta = posix::unir(&carpeta, &[texto(f, "filename")]);
        let tam = f.get("size").and_then(Value::as_u64).unwrap_or(0);
        descargar(
            paso.ctx.red,
            texto(f, "url"),
            Path::new(&ruta),
            Some(sha),
            tam,
        )?;
        sdist_python_puro(Path::new(&ruta))?;
        let antes = listar(&ruedas)?;
        correr(
            paso.ctx,
            cadenas(&[
                uv,
                "build",
                "--quiet",
                "--wheel",
                "--out-dir",
                &ruedas,
                "--python",
                python,
                "--exclude-newer",
                corte,
                &ruta,
            ]),
            Some(&carpeta),
            Duration::from_mins(15),
        )?;
        let nuevas: Vec<String> = listar(&ruedas)?
            .into_iter()
            .filter(|n| !antes.contains(n) && es_whl(n))
            .collect();
        let [unica] = nuevas.as_slice() else {
            return Err(rueda_no_pura(paquete, &nuevas));
        };
        if !re_rueda_pura().is_match(unica) {
            return Err(rueda_no_pura(paquete, &nuevas));
        }
        let bytes = std::fs::read(posix::unir(&ruedas, &[unica])).map_err(|e| sistema(&e))?;
        let mut hecho = p.clone();
        hecho.insert("rueda".to_owned(), Value::from(unica.as_str()));
        hecho.insert("sha256_rueda".to_owned(), Value::from(sha256_hex(&bytes)));
        hechos.push(Value::Object(hecho));
    }
    Ok((vec!["--find-links".to_owned(), ruedas], hechos))
}

fn rueda_no_pura(paquete: &str, nuevas: &[String]) -> ErrorMotor {
    let lista = if nuevas.is_empty() {
        "ninguna".to_owned()
    } else {
        nuevas.join(", ")
    };
    ErrorMotor::sin_motor(format!(
        "{paquete}: la compilación no dio una única rueda pura ({lista})"
    ))
}

/// Los nombres de `carpeta`, ordenados.
fn listar(carpeta: &str) -> Result<Vec<String>, ErrorMotor> {
    let mut nombres: Vec<String> = std::fs::read_dir(carpeta)
        .map_err(|e| sistema(&e))?
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    nombres.sort();
    Ok(nombres)
}

/// `_instalar_entorno(m, info, etapa)`: instala el entorno del motor en `etapa/.venv` y devuelve
/// lo que se anota en `motores-instalados.json`. `corte_por_defecto` es el corte de fecha de las
/// dependencias cuando `info` no trae uno (el instante actual en UTC).
///
/// # Errors
///
/// `SinMotor` si algo no cuadra con el registro (commit, lock, hashes, rueda, atestación);
/// [`ErrorMotor::Sistema`] si una orden no se pudo lanzar o no respondió; los de la red.
pub fn instalar_entorno(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    etapa: &str,
    corte_por_defecto: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let vacio = Map::new();
    let origen = m.get("origen").and_then(Value::as_object).unwrap_or(&vacio);
    let paso = Paso {
        ctx,
        m,
        origen,
        info,
        etapa,
    };
    if seguimiento::se_compila(origen) {
        return Err(ErrorMotor::sin_motor(
            "este motor se compila desde su código, y eso lo hace la versión en Python",
        ));
    }
    let uv = ruta_uv(ctx.rutas)?;
    let python = origen
        .get("python_binario")
        .and_then(Value::as_str)
        .filter(|p| !p.is_empty())
        .unwrap_or(PYTHON_ENTORNOS);
    let corte = if json_py::verdadero(info.get("corte")) {
        como_py(info.get("corte"))
    } else {
        corte_por_defecto.to_owned()
    };
    if !re_corte().is_match(&corte) {
        return Err(ErrorMotor::sin_motor(
            "corte de fecha de las dependencias no válido",
        ));
    }
    let raiz_backend = ctx.rutas.entorno().backend().unwrap_or("");
    let lock_reg = lock_del_registro(m, raiz_backend)?;
    let fuente = match texto(origen, "tipo") {
        "github-tag" | "github-commit" => paso.clonar()?,
        _ if es_rueda(origen) => paso.rueda_github()?,
        _ => paso.rueda_pypi()?,
    };
    ctx.progreso("compilando el entorno: dependencias con hashes, solo ruedas");
    let venv = posix::unir(etapa, &[".venv"]);
    let venv_python = posix::unir(&venv, &["bin", "python"]);
    correr(
        ctx,
        cadenas(&[
            &uv,
            "venv",
            "--quiet",
            "--relocatable",
            "--python",
            python,
            &venv,
        ]),
        None,
        Duration::from_mins(5),
    )?;
    let lock = posix::unir(etapa, &["requisitos.lock"]);
    if let Some(lock_reg) = lock_reg {
        return con_lock_del_registro(&paso, &uv, &venv_python, &lock_reg, corte);
    }
    let (texto_lock, enlaces, compilados) = if texto(origen, "lock").is_empty() {
        resolver_lock(
            &paso,
            &uv,
            &venv_python,
            &corte,
            fuente.requisitos.as_deref(),
        )?
    } else {
        (
            exportar_lock(&paso, &uv, &venv_python, &fuente.codigo)?,
            Vec::new(),
            Vec::new(),
        )
    };
    let marcas: &[&str] = if es_rueda(origen) {
        &[]
    } else {
        &["--require-hashes", "--only-binary", ":all:"]
    };
    paso.instalar_lock(&uv, marcas, &enlaces, &venv_python, &lock)?;
    let mut extra = Map::new();
    extra.insert(
        "commit".to_owned(),
        info.get("commit").cloned().unwrap_or(Value::Null),
    );
    extra.insert("corte".to_owned(), Value::from(corte));
    extra.insert(
        "lock_sha256".to_owned(),
        Value::from(sha256_hex(texto_lock.as_bytes())),
    );
    extra.insert(
        "paquetes".to_owned(),
        Value::from(contar_paquetes(&texto_lock)),
    );
    if !compilados.is_empty() {
        extra.insert("sdist_compilados".to_owned(), Value::Array(compilados));
    }
    Ok(extra)
}

/// El lock con hashes que fija el registro es el entorno medido; se comprueba contra
/// `requisitos_lista` y se instala tal cual, sin resolver nada nuevo.
fn con_lock_del_registro(
    paso: &Paso<'_, '_>,
    uv: &str,
    venv_python: &str,
    lock_reg: &str,
    corte: String,
) -> Result<Map<String, Value>, ErrorMotor> {
    paso.ctx
        .progreso("usando el lock con hashes que fija el registro");
    let original = leer(lock_reg)?;
    lock_cumple_requisitos(&leer_lock(&original)?, &requisitos_lista(paso.m)?)?;
    let lock = posix::unir(paso.etapa, &["requisitos.lock"]);
    escribir(&lock, &original)?;
    let marcas = ["--require-hashes", "--only-binary", ":all:"];
    paso.instalar_lock(uv, &marcas, &[], venv_python, &lock)?;
    let mut extra = Map::new();
    extra.insert(
        "commit".to_owned(),
        paso.info.get("commit").cloned().unwrap_or(Value::Null),
    );
    extra.insert("corte".to_owned(), Value::from(corte));
    extra.insert(
        "lock_registro".to_owned(),
        Value::from(posix::nombre(lock_reg)),
    );
    extra.insert(
        "lock_sha256".to_owned(),
        Value::from(sha256_hex(original.as_bytes())),
    );
    extra.insert(
        "paquetes".to_owned(),
        Value::from(leer_lock(&original)?.len()),
    );
    Ok(extra)
}

/// El `uv.lock` del repo, exportado con `--frozen`, ya trae versiones y hashes de cada
/// plataforma.
fn exportar_lock(
    paso: &Paso<'_, '_>,
    uv: &str,
    venv_python: &str,
    codigo: &str,
) -> Result<String, ErrorMotor> {
    if codigo.is_empty() {
        // El original solo exporta el lock del repo tras clonarlo; sin clon falla con NameError.
        return Err(ErrorMotor::sistema("NameError: codigo"));
    }
    paso.ctx
        .progreso("exportando el lock del repo con sus hashes");
    let lock = posix::unir(paso.etapa, &["requisitos.lock"]);
    correr(
        paso.ctx,
        cadenas(&[
            uv,
            "export",
            "--frozen",
            "--no-dev",
            "--no-emit-project",
            "--no-emit-local",
            "--format",
            "requirements-txt",
            "--python",
            venv_python,
            "-o",
            &lock,
        ]),
        Some(codigo),
        Duration::from_mins(15),
    )?;
    let texto_lock = leer(&lock)?;
    if texto_lock.trim().is_empty() || !texto_lock.contains("--hash=sha256:") {
        return Err(ErrorMotor::sin_motor(
            "el lock del repo no trae hashes; no se instala",
        ));
    }
    Ok(texto_lock)
}

/// El lock resuelto con `uv pip compile` y comprobado: devuelve su texto, los `--find-links` de
/// los sdist compilados y lo compilado.
fn resolver_lock(
    paso: &Paso<'_, '_>,
    uv: &str,
    venv_python: &str,
    corte: &str,
    requisitos: Option<&str>,
) -> Result<(String, Vec<String>, Vec<Value>), ErrorMotor> {
    // Una rueda de GitHub declara dependencias por git; su lock se resuelve sin
    // --only-binary y lo valida comprobar_lock_rueda.
    let (enlaces, compilados) = compilar_sdist(paso, venv_python, corte, uv)?;
    let lock = posix::unir(paso.etapa, &["requisitos.lock"]);
    // uv parte de las versiones que ya hay en su archivo de salida. `mover_conjunto` es el intento de
    // cambiarlas, que solo se hace con un modelo con el que probar el resultado.
    let mut conjunto = String::new();
    if !json_py::verdadero(paso.info.get("mover_conjunto")) {
        let raiz_backend = paso.ctx.rutas.entorno().backend().unwrap_or("");
        conjunto = conjunto_probado(paso.m, paso.etapa, raiz_backend)?;
        if !conjunto.is_empty() {
            escribir(&lock, &conjunto)?;
        }
    }
    let mut argv = cadenas(&[uv, "pip", "compile", "--quiet", "--generate-hashes"]);
    if !es_rueda(paso.origen) {
        argv.extend(cadenas(&["--only-binary", ":all:"]));
    }
    // Como el original: si el conjunto probado tiene avisos, esas versiones se mueven hasta donde
    // permitan los requisitos del motor. Sin red o sin respuesta válida no se mueve ninguna.
    if !conjunto.is_empty() {
        for paquete in paquetes_con_aviso(paso.ctx.red, &conjunto) {
            argv.extend(cadenas(&["--upgrade-package", &paquete]));
        }
    }
    // Paquetes que el motor declara y que Brida no usa.
    if let Some(fuera) = paso.origen.get("excluye").and_then(Value::as_array)
        && !fuera.is_empty()
    {
        let ruta = posix::unir(paso.etapa, &["excluir.txt"]);
        let nombres: Vec<&str> = fuera.iter().filter_map(Value::as_str).collect();
        escribir(&ruta, &format!("{}\n", nombres.join("\n")))?;
        argv.extend(cadenas(&["--excludes", &ruta]));
    }
    if let Some(corregidos) = corregidos(paso.origen) {
        let ruta = posix::unir(paso.etapa, &["corregidos.txt"]);
        escribir(&ruta, &format!("{}\n", corregidos.join("\n")))?;
        argv.extend(cadenas(&["--overrides", &ruta]));
    }
    argv.extend(cadenas(&["--exclude-newer", corte]));
    argv.extend(enlaces.iter().cloned());
    argv.extend(cadenas(&[
        "--python",
        venv_python,
        "--no-header",
        "-o",
        &lock,
    ]));
    // Sin requisitos el original pasa None a subprocess y falla con TypeError.
    argv.push(
        requisitos
            .ok_or_else(|| ErrorMotor::sistema("TypeError: requisitos"))?
            .to_owned(),
    );
    correr(paso.ctx, argv, None, Duration::from_mins(15))?;
    let texto_lock = leer(&lock)?;
    if tiene_lista(paso.origen) {
        // Lo resuelto tiene que cumplir lo que el registro declara.
        lock_cumple_requisitos(&leer_lock(&texto_lock)?, &requisitos_lista(paso.m)?)?;
    }
    if texto(paso.origen, "tipo") == "pypi" {
        // La rueda del propio motor tiene que ser la verificada (mismo sha256 que publica PyPI).
        let bloque = bloque_del_paquete(&texto_lock, texto(paso.origen, "paquete"), paso.version());
        let firma = format!("sha256:{}", como_py(paso.info.get("sha256")));
        if !bloque.is_some_and(|b| b.contains(&firma)) {
            return Err(ErrorMotor::sin_motor(
                "el lock no fija la rueda verificada del motor; no se instala",
            ));
        }
    } else if es_rueda(paso.origen) {
        comprobar_lock_rueda(&texto_lock, &como_py(paso.info.get("sha256")))?;
    }
    Ok((texto_lock, enlaces, compilados))
}

/// `avisos_seguridad._RE_LOCK`: pares (paquete, versión) del lock con hashes.
fn pares_lock(texto: &str) -> Vec<(String, String)> {
    let re = compilar_regex(r"(?m)^([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][0-9.]*)(?:\s|$)");
    re.captures_iter(texto)
        .filter_map(|c| Some((c.get(1)?.as_str().to_owned(), c.get(2)?.as_str().to_owned())))
        .collect()
}

/// `avisos_seguridad.paquetes_con_aviso(texto)`: los paquetes del lock con algún aviso de OSV;
/// ninguno si no se puede consultar o la respuesta está incompleta.
fn paquetes_con_aviso(red: &dyn Red, texto: &str) -> Vec<String> {
    let pares = pares_lock(texto);
    if pares.is_empty() {
        return Vec::new();
    }
    let consultas: Vec<Value> = pares
        .iter()
        .map(|(nombre, version)| {
            serde_json::json!({
                "package": {"name": nombre, "ecosystem": "PyPI"},
                "version": version,
            })
        })
        .collect();
    let cuerpo = serde_json::json!({"queries": consultas});
    let Ok(dato) = red.post_json("https://api.osv.dev/v1/querybatch", &cuerpo) else {
        return Vec::new();
    };
    let Some(resultados) = dato.get("results").and_then(Value::as_array) else {
        return Vec::new();
    };
    if resultados.len() != pares.len() {
        return Vec::new();
    }
    let mut con_aviso = std::collections::BTreeSet::new();
    for ((nombre, _), resultado) in pares.iter().zip(resultados) {
        let con_vuln = resultado
            .get("vulns")
            .and_then(Value::as_array)
            .is_some_and(|vulns| {
                vulns
                    .iter()
                    .any(|aviso| aviso.get("id").and_then(Value::as_str).is_some())
            });
        if con_vuln {
            con_aviso.insert(nombre.clone());
        }
    }
    con_aviso.into_iter().collect()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_paquetes_con_aviso_salen_del_lock_y_de_la_respuesta_de_osv() {
        use serde_json::json;

        use super::super::red::RedFija;

        let lock = "anyio==4.16.0\nnumpy==2.5.5\n    --hash=sha256:aa\nharu==1.0 \n";
        let url = "https://api.osv.dev/v1/querybatch";
        let mut respuestas = Map::new();
        respuestas.insert(
            url.to_owned(),
            json!({"results": [
                {"vulns": []},
                {"vulns": [{"id": "GHSA-prueba"}]},
                {"vulns": [{"id": "CVE-2026-1"}]},
            ]}),
        );
        let red = RedFija { respuestas };
        assert_eq!(
            paquetes_con_aviso(&red, lock),
            vec!["haru".to_owned(), "numpy".to_owned()]
        );
        assert_eq!(
            paquetes_con_aviso(&red, "sin pares\n"),
            Vec::<String>::new()
        );
        // Una respuesta incompleta, sin avisos con id o ausente no mueve nada.
        let mut corta = Map::new();
        corta.insert(url.to_owned(), json!({"results": [{"vulns": []}]}));
        assert_eq!(
            paquetes_con_aviso(&RedFija { respuestas: corta }, lock),
            Vec::<String>::new()
        );
        let mut sin_id = Map::new();
        sin_id.insert(
            url.to_owned(),
            json!({"results": [{"vulns": []}, {"vulns": [{}]}, {"vulns": []}]}),
        );
        assert_eq!(
            paquetes_con_aviso(&RedFija { respuestas: sin_id }, lock),
            Vec::<String>::new()
        );
        assert_eq!(
            paquetes_con_aviso(&RedFija::default(), lock),
            Vec::<String>::new()
        );
        let mut con_bytes = Map::new();
        con_bytes.insert(
            url.to_owned(),
            json!({"__bytes__": json!({"results": [
                {"vulns": []},
                {"vulns": [{"id": "GHSA-prueba"}]},
                {"vulns": []},
            ]})
            .to_string()}),
        );
        assert_eq!(
            paquetes_con_aviso(
                &RedFija {
                    respuestas: con_bytes
                },
                lock
            ),
            vec!["numpy".to_owned()]
        );
    }

    #[test]
    fn el_bloque_del_paquete_llega_hasta_la_siguiente_cabecera() {
        let lock = "otro==1\n    --hash=sha256:aa\neje==1.0\n    --hash=sha256:bb\n    # via x\neje-b==2\n";
        assert_eq!(
            bloque_del_paquete(lock, "eje", "1.0"),
            Some("eje==1.0\n    --hash=sha256:bb\n    # via x\n"),
            "el bloque termina antes de eje-b"
        );
        assert_eq!(
            bloque_del_paquete("eje==1.0b1\n", "eje", "1.0"),
            None,
            "«eje==1.0» no casa con «eje==1.0b1»: sigue un carácter de palabra"
        );
        assert_eq!(
            bloque_del_paquete("eje==1.0", "eje", "1.0"),
            Some("eje==1.0"),
            "hasta el final del texto"
        );
    }
}
