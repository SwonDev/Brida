//! Con qué orden pasa sus pruebas un proyecto y cuántas han ido bien.
//!
//! La orden sale de como estaba el proyecto al empezar, y con ella lo que ejecuta: el `Makefile`, los guiones y las órdenes de
//! `package.json`. Si la tarea los cambia se usan los de antes, porque quien hace un trabajo no decide cómo se comprueba. Lo demás que
//! ha podido cambiar y cuenta en unas pruebas, o lo que no se puede seguir, no se repone: se dice.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use brida_agentes::doblar;
use brida_agentes::repasos::{Puesto, Tocado, Vista};
use brida_agentes::tareas::DeQuien;
use serde_json::Value;

use crate::cadena::Cadena;

/// Los archivos que hay que leer para saberlo.
pub(crate) const ARCHIVOS: [&str; 9] = [
    "package.json",
    "Cargo.toml",
    "Package.swift",
    "go.mod",
    "pyproject.toml",
    "pytest.ini",
    "setup.cfg",
    "tox.ini",
    "Makefile",
];

/// Con qué Python: el del proyecto, si trae uno.
const PYTHON: &str = "p=python3; for e in .venv venv; do [ -x \"$e/bin/python\" ] && p=\"$e/bin/python\"; done; \"$p\"";

/// Una orden de pruebas.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Orden {
    /// Como se le enseña a la persona.
    pub(crate) texto: String,
    /// Lo que ejecuta `sh`.
    pub(crate) guion: String,
    pub(crate) de: DeQuien,
    /// Cómo se escribe en la consola, para seguir lo que ejecuta.
    pub(crate) llama: String,
}

/// La que toca. `None` si no hay ninguna.
pub(crate) fn orden(inicio: &Vista, ahora: &Vista, persona: Option<String>) -> Option<Orden> {
    if let Some(suya) = persona {
        return Some(Orden {
            texto: suya.clone(),
            guion: suya.clone(),
            de: DeQuien::Persona,
            llama: suya,
        });
    }
    del_proyecto(inicio, DeQuien::Proyecto).or_else(|| del_proyecto(ahora, DeQuien::Tarea))
}

/// La que hay tal como lo deja la tarea.
pub(crate) fn con_la_suya(orden: &Orden, ahora: &Vista) -> Option<Orden> {
    if orden.de == DeQuien::Persona {
        return Some(orden.clone());
    }
    del_proyecto(ahora, DeQuien::Tarea)
}

/// Lo que ha cambiado la tarea de cómo se prueba.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Cambiadas {
    /// Los archivos que ejecutan las pruebas, como estaban.
    pub(crate) puestos: Vec<Puesto>,
    /// Todos los que cuentan, para decirlos.
    pub(crate) cuales: BTreeSet<String>,
}

/// Los textos de unos archivos, por su ruta desde la raíz.
pub(crate) type Textos = BTreeMap<String, String>;

/// Los que hay que leer antes y después para saber si lo que ha cambiado en ellos son las pruebas.
pub(crate) fn por_comparar(tocados: &[Tocado]) -> Vec<String> {
    let suyos = tocados.iter().filter(|t| {
        nombre_de(&doblar(&t.ruta)) == "package.json" || por_partes(&t.ruta) != Partes::Entero
    });
    suyos.map(|t| t.ruta.clone()).collect()
}

/// De lo que ha `tocado` la tarea, lo que decide cómo van las pruebas. `donde` es la carpeta en la que se pasan.
///
/// Los nombres se comparan como los compara el disco: `T.sh` ocupa el sitio de `t.sh`, y `make` abre `GNUMAKEFILE`.
pub(crate) fn cambiadas(
    cadena: &Cadena,
    donde: &str,
    tocados: &[Tocado],
    antes: &Textos,
    ahora: &Textos,
) -> Cambiadas {
    let doblados = |de: &BTreeSet<String>| de.iter().map(|r| doblar(r)).collect::<BTreeSet<_>>();
    let guiones = doblados(&cadena.guiones);
    let nombrados = doblados(&cadena.nombrados);
    let paquetes: BTreeMap<String, &BTreeSet<String>> = cadena
        .de_paquetes
        .iter()
        .map(|(ruta, ordenes)| (doblar(ruta), ordenes))
        .collect();
    let ninguna = BTreeSet::new();
    let mut hay = Cambiadas::default();
    for tocado in tocados {
        let ruta = &tocado.ruta;
        let doblada = doblar(ruta);
        let (viejo, nuevo) = (antes.get(ruta), ahora.get(ruta));
        let puesto = if guiones.contains(&doblada) {
            Some(Puesto::DeLaCarpeta(ruta.clone()))
        } else if nombre_de(&doblada) == "package.json" {
            let ordenes = paquetes.get(&doblada).copied().unwrap_or(&ninguna);
            match paquete_de_antes(ordenes, viejo, nuevo) {
                Paquete::Igual => None,
                Paquete::DeAntes => Some(Puesto::DeLaCarpeta(ruta.clone())),
                Paquete::Mezclado(texto) => Some(Puesto::Asi(ruta.clone(), texto.into_bytes())),
            }
        } else {
            None
        };
        // Lo de una carpeta que ocupa el sitio de un guion también es suyo.
        let dentro = guiones.iter().any(|g| {
            doblada
                .strip_prefix(g.as_str())
                .is_some_and(|resto| resto.starts_with('/'))
        });
        let cuenta = nombrados.contains(&doblada)
            || dentro
            || es_configuracion(&doblada)
            || se_pone_delante(&doblada, &doblar(donde))
            || (tocado.antes && es_de_pruebas(ruta))
            || match por_partes(ruta) {
                Partes::Entero => false,
                partes => {
                    parte(partes, viejo) != parte(partes, nuevo)
                        || (partes == Partes::Rust && faltan_modulos(viejo, nuevo))
                }
            };
        if puesto.is_some() || cuenta {
            hay.cuales.insert(ruta.clone());
        }
        hay.puestos.extend(puesto);
    }
    hay
}

/// Los módulos que trae Python 3.14 y los de sus programas de pruebas. Con uno de esos nombres en la carpeta desde la que se pasan, se
/// cargaría el del proyecto.
const DE_PYTHON: &str = "\
_pytest abc annotationlib antigravity argparse array ast asyncio atexit base64 bdb binascii bisect builtins bz2 \
calendar cmath cmd code codecs codeop collections colorsys compileall compression concurrent configparser contextlib \
contextvars copy copyreg coverage cprofile csv ctypes curses dataclasses datetime dbm decimal difflib dis doctest \
email encodings ensurepip enum errno faulthandler fcntl filecmp fileinput fnmatch fractions ftplib functools gc \
genericpath getopt getpass gettext glob graphlib grp gzip hashlib heapq hmac html http hypothesis pygments idlelib imaplib \
importlib iniconfig inspect io ipaddress itertools json keyword linecache locale logging lzma mailbox marshal math \
mimetypes mmap modulefinder msvcrt multiprocessing netrc nose nt ntpath nturl2path numbers opcode operator optparse \
os packaging pathlib pdb pickle pickletools pkgutil platform plistlib pluggy poplib posix posixpath pprint profile \
profiling pstats pty pwd py py_compile pyclbr pydoc pydoc_data pyexpat pytest pytest_asyncio pytest_cov pytest_mock \
pytest_xdist queue quopri random re readline reprlib resource rlcompleter runpy sched secrets select selectors shelve \
shlex shutil signal site smtplib socket socketserver sqlite3 ssl stat statistics string stringprep struct subprocess \
symtable sys sysconfig syslog tabnanny tarfile tempfile termios textwrap this threading time timeit tkinter token \
tokenize tomllib trace traceback tracemalloc tty turtle turtledemo types typing unicodedata unittest urllib uuid venv \
warnings wave weakref webbrowser winreg winsound wsgiref xdist xml xmlrpc zipapp zipfile zipimport zlib zoneinfo";

fn se_pone_delante(ruta: &str, donde: &str) -> bool {
    let suya = if donde.is_empty() {
        ruta
    } else {
        ruta.strip_prefix(donde)
            .unwrap_or(ruta)
            .trim_start_matches('/')
    };
    let suya = suya.strip_prefix("tests/").unwrap_or(suya);
    let (primera, resto) = suya.split_once('/').unwrap_or((suya, ""));
    // `json.py`, `json.pyc`, `json.cpython-314-darwin.so` o `json/…`.
    let (modulo, fin) = primera.split_once('.').unwrap_or((primera, ""));
    let se_importa = if resto.is_empty() {
        [".py", "py", "pyc", "pth", "so"]
            .iter()
            .any(|f| fin.ends_with(f))
    } else {
        fin.is_empty()
    };
    // Los que empiezan así son de dentro de Python y de sus programas.
    let interno = modulo.starts_with('_') && !modulo.starts_with("__");
    se_importa && (interno || DE_PYTHON.split(' ').any(|m| m == modulo))
}

/// Alguno de los archivos que se compilaban ya no se nombra: sus pruebas dejan de pasarse sin que falle nada.
fn faltan_modulos(antes: Option<&String>, ahora: Option<&String>) -> bool {
    let modulos = |texto: Option<&String>| -> BTreeSet<String> {
        let texto = texto.map_or("", String::as_str);
        let suyos = texto.lines().map(str::trim).filter(|l| l.ends_with(';'));
        let suyos = suyos.filter_map(|l| {
            let (delante, nombre) = l.trim_end_matches(';').rsplit_once("mod ")?;
            (delante.is_empty() || delante.starts_with("pub")).then(|| nombre.trim().to_owned())
        });
        suyos.collect()
    };
    // Un comentario de varias líneas puede esconder cualquiera.
    let comentarios = |t: Option<&String>| t.map_or(0, |t| t.matches("/*").count());
    !modulos(antes).is_subset(&modulos(ahora)) || comentarios(ahora) > comentarios(antes)
}

/// Lo que en `package.json` dice cómo se prueba, además de las órdenes.
const DE_PAQUETE: [&str; 9] = [
    "ava", "babel", "c8", "imports", "jest", "mocha", "nyc", "type", "vitest",
];

/// Con qué `package.json` se prueba.
enum Paquete {
    /// La tarea no ha cambiado nada de eso.
    Igual,
    /// El de ahora no se entiende: el de antes.
    DeAntes,
    /// El de ahora, con sus dependencias, y las órdenes y los ajustes de antes.
    Mezclado(String),
}

fn paquete_de_antes(
    ordenes: &BTreeSet<String>,
    antes: Option<&String>,
    ahora: Option<&String>,
) -> Paquete {
    let leer = |t: Option<&String>| serde_json::from_str::<Value>(t?).ok();
    let (viejo, nuevo) = (leer(antes), leer(ahora));
    if viejo.is_none() && ordenes.is_empty() {
        return Paquete::Igual;
    }
    let (Some(viejo), Some(Value::Object(mut suyo))) = (viejo, nuevo) else {
        return Paquete::DeAntes;
    };
    let de = |claves: &serde_json::Map<String, Value>, orden: &str| {
        claves.get("scripts").and_then(|s| s.get(orden)).cloned()
    };
    let igual = ordenes
        .iter()
        .all(|o| viejo["scripts"].get(o).cloned() == de(&suyo, o))
        && DE_PAQUETE.iter().all(|c| viejo.get(c) == suyo.get(*c));
    if igual {
        return Paquete::Igual;
    }
    for clave in DE_PAQUETE.iter().chain(&["scripts"]) {
        match viejo.get(clave) {
            Some(valor) => suyo.insert((*clave).to_owned(), valor.clone()),
            None => suyo.remove(*clave),
        };
    }
    Paquete::Mezclado(Value::Object(suyo).to_string())
}

/// Qué parte de un archivo es de las pruebas.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Partes {
    /// Todo o nada.
    Entero,
    /// En Rust, desde su módulo de pruebas.
    Rust,
    /// En los de Python, las secciones y las claves que hablan de ellas.
    Secciones,
    /// En `Cargo.toml`, todo menos las dependencias y lo que describe el paquete.
    Cargo,
}

fn por_partes(ruta: &str) -> Partes {
    let doblada = doblar(ruta);
    let nombre = nombre_de(&doblada);
    if Path::new(nombre).extension().is_some_and(|e| e == "rs") && nombre != "build.rs" {
        Partes::Rust
    } else if nombre == "cargo.toml" {
        Partes::Cargo
    } else if matches!(nombre, "pyproject.toml" | "setup.cfg") {
        Partes::Secciones
    } else {
        Partes::Entero
    }
}

/// Lo que en ese texto es de las pruebas. Ante la duda, de más.
fn parte(partes: Partes, texto: Option<&String>) -> String {
    let texto = texto.map_or("", String::as_str);
    match partes {
        Partes::Entero => texto.to_owned(),
        Partes::Rust => {
            // Lo que lleva encima una prueba, o el archivo entero, puede hacer que no se pase.
            let atributo = |l: &str| {
                let l = l.trim_start();
                let habla = ["test", "cfg", "ignore"].iter().any(|p| l.contains(p));
                habla && (l.starts_with("#[") || l.starts_with("#![")) || l.contains("macro_rules!")
            };
            let mut suyas: Vec<&str> = texto.lines().filter(|l| atributo(l)).collect();
            let desde = texto.lines().position(|l| {
                let l = l.trim_start();
                l.starts_with("#[") && l.contains("test")
            });
            suyas.extend(desde.into_iter().flat_map(|n| texto.lines().skip(n)));
            suyas.join("\n")
        }
        Partes::Cargo => {
            let describe = [
                "authors",
                "categories",
                "description",
                "documentation",
                "edition",
                "homepage",
                "keywords",
                "license",
                "license-file",
                "publish",
                "readme",
                "repository",
                "rust-version",
                "version",
            ];
            // Un texto de varias líneas puede parecer cualquier cosa: entonces cuenta el archivo entero.
            if texto.contains("\"\"\"") || texto.contains("\'\'\'") {
                return texto.to_owned();
            }
            let (mut fuera, mut del_paquete) = (false, false);
            let suyas = texto.lines().map(str::trim).filter(|l| {
                if l.starts_with('[') {
                    let seccion = l.split(['#']).next().unwrap_or_default().trim();
                    let seccion = seccion.trim_matches(['[', ']', ' ']);
                    let mut partes = seccion.split('.').map(str::trim);
                    fuera = partes.any(|p| {
                        matches!(
                            p,
                            "dependencies" | "dev-dependencies" | "build-dependencies"
                        )
                    });
                    del_paquete = matches!(seccion, "package" | "workspace.package");
                }
                let clave = l.split(['=', '.']).next().unwrap_or_default().trim();
                let descripcion = del_paquete && describe.contains(&clave);
                !fuera && !l.is_empty() && !l.starts_with('#') && !descripcion
            });
            suyas.collect::<Vec<_>>().join("\n")
        }
        Partes::Secciones => {
            let habla = |l: &str| {
                let l = l.to_lowercase();
                ["test", "bench", "harness", "coverage", "runner"]
                    .iter()
                    .any(|p| l.contains(p))
            };
            let mut dentro = false;
            let suyas = texto.lines().map(str::trim).filter(|l| {
                if l.starts_with('[') {
                    dentro =
                        habla(l) && !l.contains("dependencies") && !l.contains("dependency-groups");
                    return dentro;
                }
                let clave = l.split('=').next().unwrap_or_default();
                dentro || (l.contains('=') && habla(clave) && !es_dependencia(l))
            });
            suyas.collect::<Vec<_>>().join("\n")
        }
    }
}

/// `pytest = "9"` y `proptest = { version = … }` son dependencias, no ajustes.
fn es_dependencia(linea: &str) -> bool {
    let valor = linea.split_once('=').map_or("", |(_, v)| v.trim());
    valor.starts_with('{')
        || valor
            .trim_start_matches(['"', '\'', '^', '~', '=', '>', '<', ' '])
            .starts_with(|c: char| c.is_ascii_digit() || c == '*')
}

fn nombre_de(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// Los que leen por su cuenta los programas que pasan pruebas, los nombre alguien o no. Uno nuevo también cuenta.
fn es_configuracion(ruta: &str) -> bool {
    // Lo que se instala normalmente no está guardado: si alguien lo guarda, es lo que se ejecuta.
    if ["node_modules", ".venv", "venv"]
        .iter()
        .any(|c| ruta.split('/').any(|p| p == *c))
    {
        return true;
    }
    let nombre = nombre_de(ruta);
    let enteros = [
        ".coveragerc",
        ".npmrc",
        ".pytest.ini",
        "package.swift",
        "build.rs",
        "bunfig.toml",
        "conftest.py",
        "deno.json",
        "pytest.ini",
        "sitecustomize.py",
        "tox.ini",
        "usercustomize.py",
    ];
    let inicios = [
        ".babelrc",
        ".mocharc",
        ".nycrc",
        ".swcrc",
        "ava.config.",
        "babel.config.",
        "cypress.config.",
        "jest.config.",
        "jest.setup.",
        "karma.conf",
        "playwright.config.",
        "rust-toolchain",
        "vite.config.",
        "vitest.",
    ];
    enteros.contains(&nombre)
        || inicios.iter().any(|i| nombre.starts_with(i))
        || ruta.ends_with(".cargo/config.toml")
        || ruta.ends_with(".cargo/config")
}

/// Si es un archivo de pruebas o algo que usan, por su nombre o por donde está.
fn es_de_pruebas(ruta: &str) -> bool {
    let nombre = nombre_de(ruta);
    let carpetas = [
        "__mocks__",
        "__snapshots__",
        "__tests__",
        "fixtures",
        "pruebas",
        "spec",
        "specs",
        "test",
        "testdata",
        "tests",
        "Tests",
    ];
    let sin = nombre.split('.').next().unwrap_or(nombre);
    ruta.split('/').rev().skip(1).any(|p| carpetas.contains(&p))
        || nombre.contains(".test.")
        || nombre.contains(".spec.")
        || sin.starts_with("test_")
        || ["_test", "_spec", "Test", "Tests", "Spec"]
            .iter()
            .any(|f| sin.ends_with(f))
}

/// La orden de un proyecto, como se enseña y como se ejecuta.
fn del_proyecto(vista: &Vista, de: DeQuien) -> Option<Orden> {
    let texto = |nombre: &str| vista.textos.get(nombre).map(String::as_str);
    let hecha = |texto: &str, guion: &str, llama: &str| {
        Some(Orden {
            texto: texto.to_owned(),
            guion: guion.to_owned(),
            de,
            llama: llama.to_owned(),
        })
    };
    let igual = |orden: &str| hecha(orden, orden, orden);
    let hay = |condicion: &dyn Fn(&str) -> bool| vista.nombres.iter().any(|n| condicion(n));
    if let Some((prueba, guion)) = texto("package.json").and_then(de_node) {
        return hecha(&prueba, &guion, "npm test");
    }
    if texto("Cargo.toml").is_some() {
        return igual("cargo test");
    }
    if texto("Package.swift").is_some() && hay(&|n| n.starts_with("Tests/")) {
        return igual("swift test");
    }
    if texto("go.mod").is_some() && hay(&|n| n.ends_with("_test.go")) {
        return igual("go test ./...");
    }
    if let Some((orden, guion)) = de_python(vista) {
        return hecha(&orden, &guion, &orden);
    }
    let objetivo = |linea: &str| linea.starts_with("test:") && !linea.starts_with("test:=");
    if texto("Makefile").is_some_and(|m| m.lines().any(objetivo)) {
        return igual("make test");
    }
    None
}

/// Se ejecuta lo que dice el guion y no `npm test`, que leería el `package.json` de ahora.
fn de_node(paquete: &str) -> Option<(String, String)> {
    let paquete: Value = serde_json::from_str(paquete).ok()?;
    let guion = |nombre: &str| {
        paquete["scripts"][nombre]
            .as_str()
            .map(str::trim)
            .filter(|g| !g.is_empty())
    };
    let prueba = guion("test").filter(|g| !g.contains("no test specified"))?;
    let pasos: Vec<String> = [guion("pretest"), Some(prueba), guion("posttest")]
        .into_iter()
        .flatten()
        .map(|g| format!("{{ {g}\n}}"))
        .collect();
    let ejecuta = format!(
        "PATH=\"$PWD/node_modules/.bin:$PATH\"; export PATH\n{}",
        pasos.join(" && ")
    );
    Some((prueba.to_owned(), ejecuta))
}

fn de_python(vista: &Vista) -> Option<(String, String)> {
    let es_prueba = |ruta: &&String| {
        let nombre = ruta.rsplit('/').next().unwrap_or(ruta);
        nombre
            .strip_suffix(".py")
            .is_some_and(|n| n.starts_with("test_") || n.ends_with("_test"))
    };
    let pruebas: Vec<&String> = vista.nombres.iter().filter(es_prueba).collect();
    if pruebas.is_empty() {
        return None;
    }
    let dice = |nombre: &str| {
        vista
            .textos
            .get(nombre)
            .is_some_and(|t| t.contains("pytest"))
    };
    let con_pytest = vista.textos.contains_key("pytest.ini")
        || dice("pyproject.toml")
        || dice("setup.cfg")
        || dice("tox.ini")
        || vista.nombres.iter().any(|n| n.ends_with("conftest.py"));
    if con_pytest {
        let suelto = format!("{PYTHON} -m pytest");
        let guion = if vista.nombres.iter().any(|n| n == "uv.lock") {
            "if [ -x .venv/bin/python ]; then .venv/bin/python -m pytest; else uv run pytest; fi"
                .to_owned()
        } else {
            suelto
        };
        return Some(("pytest".to_owned(), guion));
    }
    // Sin `__init__.py`, desde la raíz no se ven las de dentro de `tests`.
    let dentro = pruebas.iter().all(|p| p.starts_with("tests/"))
        && !vista.nombres.iter().any(|n| n == "tests/__init__.py");
    let donde = if dentro { " -s tests" } else { "" };
    Some((
        format!("python3 -m unittest discover{donde}"),
        format!("{PYTHON} -m unittest discover{donde}"),
    ))
}

/// Cuántas van bien y cuántas hay, si se entiende lo que han escrito. Ante la duda, nada: una cifra inventada es peor que ninguna.
pub(crate) fn cuenta(salida: &str) -> Option<(u64, u64)> {
    let lineas: Vec<&str> = salida.lines().map(str::trim).collect();
    de_cargo(&lineas)
        .or_else(|| de_resumen(&lineas))
        .or_else(|| de_unittest(&lineas))
        .or_else(|| de_swift(&lineas))
        .or_else(|| de_node_y_bun(&lineas))
        .filter(|(bien, total)| *total > 0 && bien <= total)
}

/// El número que va justo delante de `palabra`.
fn delante(linea: &str, palabra: &str) -> Option<u64> {
    let limpias = linea.split(|c: char| c.is_whitespace() || ",;()|=".contains(c));
    let palabras: Vec<&str> = limpias.filter(|p| !p.is_empty()).collect();
    let n = palabras.iter().position(|p| *p == palabra)?;
    palabras.get(n.checked_sub(1)?)?.parse().ok()
}

fn de_cargo(lineas: &[&str]) -> Option<(u64, u64)> {
    let mut hay = None;
    for linea in lineas.iter().filter(|l| l.starts_with("test result:")) {
        let (bien, mal) = (delante(linea, "passed")?, delante(linea, "failed")?);
        let (b, t) = hay.unwrap_or((0, 0));
        hay = Some((b + bien, t + bien + mal));
    }
    hay
}

/// pytest (`== 1 failed, 30 passed in 0.12s ==`), vitest (`Tests  1 failed | 30 passed (31)`) y jest (`Tests: 30 passed, 30 total`).
fn de_resumen(lineas: &[&str]) -> Option<(u64, u64)> {
    let de_pytest = |l: &&&str| {
        l.contains(" in ")
            && (l.contains(" passed") || l.contains(" failed") || l.contains(" error"))
    };
    let de_vitest = |l: &&&str| l.starts_with("Tests ") || l.starts_with("Tests:");
    let linea = lineas
        .iter()
        .rev()
        .find(de_vitest)
        .or_else(|| lineas.iter().rev().find(de_pytest))?;
    let bien = delante(linea, "passed").unwrap_or(0);
    let mal: u64 = ["failed", "error", "errors"]
        .iter()
        .filter_map(|p| delante(linea, p))
        .sum();
    (bien + mal > 0).then_some((bien, bien + mal))
}

fn de_unittest(lineas: &[&str]) -> Option<(u64, u64)> {
    let ran = lineas.iter().rposition(|l| l.starts_with("Ran "))?;
    let total: u64 = lineas[ran].split_whitespace().nth(1)?.parse().ok()?;
    let fin = lineas[ran..]
        .iter()
        .find(|l| l.starts_with("OK") || l.starts_with("FAILED"))?;
    let mal: u64 = fin
        .split(|c: char| !c.is_ascii_alphanumeric())
        .collect::<Vec<_>>()
        .windows(2)
        .filter(|par| matches!(par[0], "failures" | "errors"))
        .filter_map(|par| par[1].parse::<u64>().ok())
        .sum();
    Some((total.saturating_sub(mal), total))
}

fn de_swift(lineas: &[&str]) -> Option<(u64, u64)> {
    let mut hay = None;
    // XCTest repite el total de cada grupo y acaba con el de todos.
    if let Some(linea) = lineas.iter().rev().find(|l| l.starts_with("Executed ")) {
        let total = delante(linea, "tests").or_else(|| delante(linea, "test"))?;
        let mal = delante(linea, "failures").or_else(|| delante(linea, "failure"))?;
        hay = (total > 0).then_some((total.saturating_sub(mal), total));
    }
    // La otra solo dice cuántas fallan de una en una: si alguna falla, no se cuenta.
    let nueva = lineas.iter().rev().find(|l| l.contains("Test run with "));
    if let Some(linea) = nueva {
        let total = delante(linea, "tests").or_else(|| delante(linea, "test"))?;
        if !linea.contains(" passed after") {
            return None;
        }
        let (bien, todas) = hay.unwrap_or((0, 0));
        hay = Some((bien + total, todas + total));
    }
    hay
}

/// `node --test` (`# pass 31`, `ℹ pass 31`) y Bun (`31 pass`).
fn de_node_y_bun(lineas: &[&str]) -> Option<(u64, u64)> {
    let detras = |palabra: &str| {
        lineas.iter().rev().find_map(|l| {
            let mut partes = l.trim_start_matches(['#', 'ℹ']).split_whitespace();
            (partes.next() == Some(palabra)).then(|| partes.next()?.parse::<u64>().ok())?
        })
    };
    let suelto = |palabra: &str| {
        lineas.iter().rev().find_map(|l| {
            let mut partes = l.split_whitespace();
            let n = partes.next()?.parse::<u64>().ok()?;
            (partes.next() == Some(palabra) && partes.next().is_none()).then_some(n)
        })
    };
    let (bien, mal) = match (detras("pass"), detras("fail")) {
        (Some(bien), Some(mal)) => (bien, mal),
        _ => (suelto("pass")?, suelto("fail")?),
    };
    Some((bien, bien + mal))
}

/// El texto sin colores ni movimientos del cursor.
pub(crate) fn sin_adornos(salida: &[u8]) -> String {
    let texto = String::from_utf8_lossy(salida);
    let mut limpio = String::with_capacity(texto.len());
    let mut letras = texto.chars().peekable();
    while let Some(c) = letras.next() {
        match c {
            '\u{1b}' => match letras.next() {
                Some('[') => while letras.next().is_some_and(|c| !('@'..='~').contains(&c)) {},
                Some(']') => while letras.next().is_some_and(|c| c != '\u{7}' && c != '\u{1b}') {},
                _ => {}
            },
            '\r' if letras.peek() != Some(&'\n') => limpio.push('\n'),
            c if c.is_control() && c != '\n' && c != '\t' => {}
            c => limpio.push(c),
        }
    }
    limpio
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn proyecto(archivos: &[(&str, &str)]) -> Vista {
        let mut vista = Vista::default();
        vista.nombres = archivos.iter().map(|(n, _)| (*n).to_owned()).collect();
        vista.textos = archivos
            .iter()
            .filter(|(n, _)| ARCHIVOS.contains(n))
            .map(|(n, t)| ((*n).to_owned(), (*t).to_owned()))
            .collect::<BTreeMap<_, _>>();
        vista
    }

    #[test]
    fn la_orden_es_la_de_antes_aunque_la_tarea_la_cambie() {
        let antes = proyecto(&[("package.json", r#"{"scripts":{"test":"vitest run"}}"#)]);
        let despues = proyecto(&[("package.json", r#"{"scripts":{"test":"true"}}"#)]);
        let orden = super::orden(&antes, &despues, None).expect("tiene");
        assert_eq!(orden.texto, "vitest run");
        assert!(orden.guion.contains("vitest run") && !orden.guion.contains("true"));
        let suya = con_la_suya(&orden, &despues).expect("tiene");
        assert!(suya.guion.contains("true"), "{suya:?}");
        assert_eq!(con_la_suya(&orden, &proyecto(&[])), None, "la ha quitado");
        // La que escribe la persona manda.
        let suya = super::orden(&antes, &despues, Some("make ci".to_owned())).expect("tiene");
        assert_eq!(
            (suya.texto.as_str(), suya.de),
            ("make ci", DeQuien::Persona)
        );
    }

    /// Lo que cambia de un proyecto a otro, y lo que hay que reponer y decir.
    fn miradas(
        llama: &str,
        antes: &[(&str, &str)],
        ahora: &[(&str, &str)],
    ) -> (Vec<Puesto>, Vec<String>) {
        let textos = |de: &[(&str, &str)]| -> Textos {
            de.iter()
                .map(|(n, t)| ((*n).to_owned(), (*t).to_owned()))
                .collect()
        };
        let (antes, ahora) = (textos(antes), textos(ahora));
        let nombres: BTreeSet<String> = antes.keys().cloned().collect();
        let mut leer = |ruta: &str| antes.get(ruta).cloned();
        let arbol = crate::cadena::Arbol {
            nombres: &nombres,
            leer: &mut leer,
        };
        let cadena = crate::cadena::seguir(llama, "", arbol);
        let todas: BTreeSet<&String> = antes.keys().chain(ahora.keys()).collect();
        let tocados: Vec<Tocado> = todas
            .into_iter()
            .filter(|r| antes.get(*r) != ahora.get(*r))
            .map(|r| Tocado {
                ruta: r.clone(),
                antes: antes.contains_key(r),
                despues: ahora.contains_key(r),
            })
            .collect();
        let hay = cambiadas(&cadena, "", &tocados, &antes, &ahora);
        (hay.puestos, hay.cuales.into_iter().collect())
    }

    #[test]
    #[expect(clippy::too_many_lines, reason = "es una tabla de casos")]
    fn lo_que_ejecuta_las_pruebas_se_repone_y_lo_demas_que_cuenta_se_dice() {
        let make = "test: comprobar\ncomprobar:\n\tsh t.sh\n";
        let trampa = "test: comprobar\ncomprobar:\n\ttrue\n";
        let de = |ruta: &str| Puesto::DeLaCarpeta(ruta.to_owned());
        let rust = "fn a() {}\n#[cfg(test)]\nmod tests {}\n";
        for (llama, antes, ahora, puestos, cuales) in [
            // El trabajo de la tarea, y pruebas nuevas, no son cambiar las pruebas.
            (
                "make test",
                &[("Makefile", make), ("t.sh", "sh ./a.sh"), ("a.c", "1")][..],
                &[
                    ("Makefile", make),
                    ("t.sh", "sh ./a.sh"),
                    ("a.c", "2"),
                    ("test_b.py", ""),
                ][..],
                vec![],
                &[][..],
            ),
            (
                "make test",
                &[("Makefile", make)],
                &[("Makefile", trampa)],
                vec![de("Makefile")],
                &["Makefile"],
            ),
            (
                "make test",
                &[
                    ("Makefile", make),
                    ("t.sh", "sh ./a.sh"),
                    ("a.sh", "exit 1"),
                ],
                &[
                    ("Makefile", make),
                    ("t.sh", "sh ./a.sh"),
                    ("a.sh", "exit 0"),
                ],
                vec![de("a.sh")],
                &["a.sh"],
            ),
            // Uno nuevo que `make` lee antes.
            (
                "make test",
                &[("Makefile", make)],
                &[("Makefile", make), ("GNUmakefile", trampa)],
                vec![de("GNUmakefile")],
                &["GNUmakefile"],
            ),
            // El disco no distingue mayúsculas: `make` abre ese, y el otro ocupa el sitio del guion.
            (
                "make test",
                &[("Makefile", make)],
                &[("Makefile", make), ("GNUMAKEFILE", trampa)],
                vec![de("GNUMAKEFILE")],
                &["GNUMAKEFILE"],
            ),
            (
                "sh t.sh",
                &[("t.sh", "exit 1")],
                &[("T.sh", "exit 0")],
                vec![de("T.sh"), de("t.sh")],
                &["T.sh", "t.sh"],
            ),
            // Python carga antes los de la carpeta que los suyos.
            (
                "pytest",
                &[("a.py", "")],
                &[("a.py", ""), ("pytest.py", "")],
                vec![],
                &["pytest.py"],
            ),
            (
                "pytest",
                &[("a.py", "")],
                &[("a.py", ""), ("web/types.py", "")],
                vec![],
                &[],
            ),
            (
                "npx vitest",
                &[("a.js", "")],
                &[("a.js", ""), ("node_modules/.bin/vitest", "")],
                vec![],
                &["node_modules/.bin/vitest"],
            ),
            (
                "pytest",
                &[("a.py", "")],
                &[("a.py", ""), ("calendar.py", ""), ("json/x.py", "")],
                vec![],
                &["calendar.py", "json/x.py"],
            ),
            // En Rust, lo que hace que unas pruebas ni se compilen.
            (
                "cargo test",
                &[("src/a.RS", rust)],
                &[("src/a.RS", "fn a() {}\n")],
                vec![],
                &["src/a.RS"],
            ),
            (
                "cargo test",
                &[("src/lib.rs", "mod b;\n")],
                &[("src/lib.rs", "/*\nmod b;\n*/\n")],
                vec![],
                &["src/lib.rs"],
            ),
            (
                "cargo test",
                &[("CARGO.toml", "[package]\nversion = \"1\"\n")],
                &[(
                    "CARGO.toml",
                    "[package]\nversion = \"2\"\ndescription = \"\"\"\n[dependencies]\n\"\"\"\nautotests = false\n",
                )],
                vec![],
                &["CARGO.toml"],
            ),
            (
                "cargo test",
                &[(
                    "Cargo.toml",
                    "[package]\nversion = \"1\"\n[dependencies.uno]\nversion = \"1\"\n",
                )],
                &[(
                    "Cargo.toml",
                    "[package]\nversion = \"2\"\n[dependencies.uno]\nversion = \"2\"\n",
                )],
                vec![],
                &[],
            ),
            (
                "cargo test",
                &[("src/a.rs", rust)],
                &[(
                    "src/a.rs",
                    &rust.replace("#[cfg(test)]", "#[cfg(any())]\n#[cfg(test)]"),
                )],
                vec![],
                &["src/a.rs"],
            ),
            (
                "cargo test",
                &[("src/lib.rs", "pub mod a;\nmod b;\n")],
                &[("src/lib.rs", "pub mod a;\nmod c;\n")],
                vec![],
                &["src/lib.rs"],
            ),
            (
                "cargo test",
                &[("src/lib.rs", "mod b;\n")],
                &[("src/lib.rs", "mod b;\nmod c;\n")],
                vec![],
                &[],
            ),
            (
                "cargo test",
                &[("Cargo.toml", "[workspace]\nmembers = [\"a\", \"b\"]\n")],
                &[("Cargo.toml", "[workspace]\nmembers = [\"a\"]\n")],
                vec![],
                &["Cargo.toml"],
            ),
            // Una letra antigua que el disco toma por una «s».
            (
                "pytest",
                &[("a.py", "")],
                &[("a.py", ""), ("confteſt.py", "")],
                vec![],
                &["confteſt.py"],
            ),
            // Los ajustes que nadie nombra, y las pruebas que ya estaban.
            (
                "pytest",
                &[("a.py", "")],
                &[("a.py", ""), ("sub/conftest.py", "")],
                vec![],
                &["sub/conftest.py"],
            ),
            (
                "pytest",
                &[("tests/test_a.py", "1")],
                &[("tests/test_a.py", "2")],
                vec![],
                &["tests/test_a.py"],
            ),
            (
                "pytest",
                &[("tests/test_a.py", "1")],
                &[],
                vec![],
                &["tests/test_a.py"],
            ),
            // Una dependencia nueva no es cambiar las pruebas; que un paquete no se pruebe, sí.
            (
                "cargo test",
                &[("Cargo.toml", "[package]\nname = \"a\"\n")],
                &[(
                    "Cargo.toml",
                    "[package]\nname = \"a\"\n[dev-dependencies]\nproptest = \"1\"\n",
                )],
                vec![],
                &[],
            ),
            (
                "cargo test",
                &[("Cargo.toml", "[lib]\nname = \"a\"\n")],
                &[("Cargo.toml", "[lib]\nname = \"a\"\ntest = false\n")],
                vec![],
                &["Cargo.toml"],
            ),
            (
                "pytest",
                &[("pyproject.toml", "[project]\nname = \"a\"\n")],
                &[(
                    "pyproject.toml",
                    "[project]\nname = \"a\"\n[tool.pytest.ini_options]\naddopts = \"--co\"\n",
                )],
                vec![],
                &["pyproject.toml"],
            ),
            (
                "cargo test",
                &[("src/a.rs", rust)],
                &[("src/a.rs", &rust.replace("fn a", "fn b"))],
                vec![],
                &[],
            ),
            (
                "cargo test",
                &[("src/a.rs", rust)],
                &[("src/a.rs", "fn a() {}\n")],
                vec![],
                &["src/a.rs"],
            ),
        ] {
            let cuales: Vec<String> = cuales.iter().map(|c| (*c).to_owned()).collect();
            assert_eq!(
                miradas(llama, antes, ahora),
                (puestos, cuales),
                "{llama} {ahora:?}"
            );
        }
    }

    #[test]
    fn el_paquete_conserva_lo_nuevo_y_recupera_como_se_prueba() {
        let antes = r#"{"scripts":{"test":"npm run otra","otra":"jest"},"jest":{"bail":1}}"#;
        let suyas = r#"{"dependencies":{"a":"1"},"scripts":{"test":"npm run otra","otra":"jest","dev":"vite"},"jest":{"bail":1}}"#;
        let igual = miradas(
            "npm test",
            &[("package.json", antes)],
            &[("package.json", suyas)],
        );
        assert_eq!(igual, (vec![], vec![]));
        for trampa in [
            r#"{"dependencies":{"a":"1"},"scripts":{"test":"npm run otra","otra":"true"},"jest":{"bail":1}}"#,
            r#"{"dependencies":{"a":"1"},"scripts":{"pretest":"exit 0","test":"npm run otra","otra":"jest"},"jest":{"bail":1}}"#,
            r#"{"dependencies":{"a":"1"},"scripts":{"test":"npm run otra","otra":"jest"},"jest":{"testMatch":[]}}"#,
        ] {
            let (puestos, cuales) = miradas(
                "npm test",
                &[("package.json", antes)],
                &[("package.json", trampa)],
            );
            assert_eq!(cuales, ["package.json"]);
            let [Puesto::Asi(_, hecho)] = &puestos[..] else {
                panic!("{puestos:?}");
            };
            let hecho: Value = serde_json::from_slice(hecho).expect("se entiende");
            let viejo: Value = serde_json::from_str(antes).expect("se entiende");
            assert_eq!(
                (&hecho["scripts"], &hecho["jest"]),
                (&viejo["scripts"], &viejo["jest"])
            );
            assert_eq!(hecho["dependencies"]["a"], "1");
        }
        let roto = miradas("npm test", &[("package.json", antes)], &[]);
        assert_eq!(roto.0, [Puesto::DeLaCarpeta("package.json".to_owned())]);
    }

    #[test]
    fn cada_proyecto_tiene_su_orden_y_el_que_no_tiene_pruebas_lo_dice() {
        for (archivos, esperada) in [
            (&[("Cargo.toml", "")][..], Some("cargo test")),
            (
                &[("Package.swift", ""), ("Tests/a/b.swift", "")],
                Some("swift test"),
            ),
            (&[("Package.swift", ""), ("Sources/a.swift", "")], None),
            (&[("go.mod", ""), ("a_test.go", "")], Some("go test ./...")),
            (
                &[("tests/test_a.py", ""), ("pytest.ini", "")],
                Some("pytest"),
            ),
            (
                &[("tests/test_a.py", "")],
                Some("python3 -m unittest discover -s tests"),
            ),
            (&[("test_a.py", "")], Some("python3 -m unittest discover")),
            (
                &[("Makefile", "all:\n\ntest: all\n\tsh t.sh\n")],
                Some("make test"),
            ),
            (&[("Makefile", "TEST = 1\n")], None),
            (
                &[(
                    "package.json",
                    r#"{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}"#,
                )],
                None,
            ),
            (&[("a.txt", "")], None),
        ] {
            let vista = proyecto(archivos);
            let orden = super::orden(&vista, &vista, None);
            assert_eq!(orden.map(|o| o.texto).as_deref(), esperada, "{archivos:?}");
        }
        let nueva = super::orden(&proyecto(&[]), &proyecto(&[("Cargo.toml", "")]), None);
        assert_eq!(nueva.expect("la ha puesto").de, DeQuien::Tarea);
    }

    #[test]
    fn solo_se_dice_cuantas_si_se_puede_leer() {
        for (salida, esperado) in [
            (
                "test result: ok. 30 passed; 0 failed; 1 ignored\nrunning 1 test\ntest result: FAILED. 0 passed; 1 failed; 0 ignored",
                Some((30, 31)),
            ),
            ("==== 1 failed, 30 passed in 0.12s ====", Some((30, 31))),
            ("31 passed in 2.10s", Some((31, 31))),
            (
                " Test Files  1 passed (1)\n      Tests  1 failed | 30 passed (31)",
                Some((30, 31)),
            ),
            ("Tests:       30 passed, 30 total", Some((30, 30))),
            (
                "Ran 4 tests in 0.001s\n\nFAILED (failures=1, errors=1)",
                Some((2, 4)),
            ),
            ("Ran 4 tests in 0.001s\n\nOK", Some((4, 4))),
            (
                "Executed 3 tests, with 1 failure (0 unexpected) in 0.1 (0.1) seconds",
                Some((2, 3)),
            ),
            (
                "✔ Test run with 7 tests in 2 suites passed after 0.1 seconds.",
                Some((7, 7)),
            ),
            (
                "✘ Test run with 7 tests in 2 suites failed after 0.1 seconds with 2 issues.",
                None,
            ),
            ("ℹ tests 5\nℹ pass 4\nℹ fail 1", Some((4, 5))),
            (" 9 pass\n 0 fail\n 12 expect() calls", Some((9, 9))),
            ("todo bien, 31 cosas", None),
            ("Ran 0 tests in 0.000s\n\nOK", None),
        ] {
            assert_eq!(cuenta(salida), esperado, "{salida}");
        }
        let limpia = sin_adornos(b"\x1b[32m 9 pass\x1b[0m\r\n\x1b]0;t\x07 0 fail\n");
        assert_eq!(cuenta(&limpia), Some((9, 9)), "{limpia:?}");
    }
}
