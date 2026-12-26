//! Las herramientas de desarrollo que la persona tiene en su carpeta, y la casa en la que las encuentra la tarea.
//!
//! Homebrew y Xcode están fuera de la carpeta personal y se leen sin más. Lo que se instala dentro (`~/.cargo`, `~/.nvm`,
//! `~/.local`…) se busca por su nombre y solo se abre la carpeta de esa versión: al lado suelen estar las claves.

use std::fs;
use std::io::{self, Write as _};
use std::os::unix::fs::{PermissionsExt as _, symlink};
use std::path::{Path, PathBuf};

use brida_nucleo::Entorno;
use brida_nucleo::util::es_ejecutable;

use crate::textos::{self, Frase};

/// Lo que se busca. Solo programas que un proyecto necesita para compilarse o probarse.
const NOMBRES: [&str; 43] = [
    "git",
    "curl",
    "node",
    "npm",
    "npx",
    "corepack",
    "pnpm",
    "pnpx",
    "yarn",
    "bun",
    "bunx",
    "deno",
    "python3",
    "python",
    "pip3",
    "uv",
    "uvx",
    "poetry",
    "ruff",
    "pytest",
    "cargo",
    "rustc",
    "rustup",
    "rustfmt",
    "cargo-fmt",
    "cargo-clippy",
    "clippy-driver",
    "rustdoc",
    "go",
    "gofmt",
    "ruby",
    "gem",
    "bundle",
    "java",
    "javac",
    "gradle",
    "mvn",
    "just",
    "cmake",
    "ninja",
    "swiftlint",
    "swiftformat",
    "xcodegen",
];

/// Dónde suelen estar, por si quien lanza la tarea no trae el `PATH` del terminal de la persona.
const CARPETAS: [&str; 7] = [
    ".local/bin",
    ".cargo/bin",
    ".bun/bin",
    ".deno/bin",
    ".volta/bin",
    "Library/pnpm",
    "go/bin",
];

/// Datos de esas herramientas, sin claves, que se leen y no se cambian.
const DATOS: [&str; 3] = [".local/share/uv/python", ".pyenv/versions", "go/pkg/mod"];
/// Donde Bun instala los programas globales, sin nada más.
const GLOBAL_DE_BUN: &str = ".bun/install/global";
/// Donde Playwright guarda sus navegadores. Solo Chromium funciona dentro de un recinto: Firefox y `WebKit` necesitan los
/// servicios de pantalla y de permisos de macOS.
const NAVEGADORES: &str = "Library/Caches/ms-playwright";

/// `swift` monta su propio recinto, y macOS no deja poner uno dentro de otro. Su compilador nuevo, además, enlaza en
/// `/private/tmp` sin preguntar por los temporales, que son de todas las tareas: el de siempre usa los suyos.
const SWIFT: &str = r#"#!/bin/sh
# Brida: el recinto de la tarea ya encierra a swift, y macOS no admite dos.
orden=$1
case "$orden" in
    build|test|run|package) shift ;;
    *) exec /usr/bin/swift "$@" ;;
esac
case "$orden $*" in
    package*|*--build-system*) exec /usr/bin/swift "$orden" --disable-sandbox "$@" ;;
    *) exec /usr/bin/swift "$orden" --disable-sandbox --build-system native "$@" ;;
esac
"#;

/// `xcodebuild`, que falla sin decir que es por el recinto. Solo se explica cuando falla y era de lo que no se puede encerrar: un
/// error de compilación ya se entiende. Deja además una marca, para que Brida se lo diga a la persona.
const XCODEBUILD: &str = r#"#!/bin/sh
# Brida: si Xcode no puede hacer esto encerrado, dice por qué y qué usar.
/usr/bin/xcodebuild "$@"
codigo=$?
[ "$codigo" -eq 0 ] && exit 0
limite= proyecto= anterior=
for palabra in "$@"; do
    case "$anterior" in -project | -workspace) proyecto=$palabra ;; esac
    case "$palabra" in
        test | test-without-building) limite=pruebas ;;
        -target | -alltargets) limite=${limite:-destino} ;;
        *[Ss]imulator*) limite=${limite:-simulador} ;;
    esac
    anterior=$palabra
done
con_paquetes() { grep -qs SwiftPackageReference "$@"; }
if [ -z "$proyecto" ] && [ -f Package.swift ] && ! ls -d ./*.xcodeproj ./*.xcworkspace >/dev/null 2>&1; then
    limite=paquete
elif con_paquetes "$proyecto/project.pbxproj" ./*.xcodeproj/project.pbxproj "${proyecto%/*}"/*/*.xcodeproj/project.pbxproj; then
    limite=dependencias
fi
if [ -n "$limite" ]; then
    cat "${0%/bin/*}/limites/$limite" >&2
    mkdir -p "$HOME/.brida" && : > "$HOME/.brida/limite-$limite"
fi
exit "$codigo"
"#;

/// `xcrun swift` y `xcrun xcodebuild` son los mismos programas por otra puerta.
const XCRUN: &str = r#"#!/bin/sh
# Brida: lleva a swift y a xcodebuild por donde funcionan encerrados.
case "$1" in
    swift | xcodebuild) orden=$1; shift; exec "${0%/*}/$orden" "$@" ;;
    *) exec /usr/bin/xcrun "$@" ;;
esac
"#;

/// Lo que Xcode no puede hacer dentro de un recinto, con el nombre de su marca.
const LIMITES: [(&str, Frase); 5] = [
    ("pruebas", textos::XCODE_PRUEBAS),
    ("destino", textos::XCODE_DESTINO),
    ("simulador", textos::XCODE_SIMULADOR),
    ("paquete", textos::XCODE_PAQUETE),
    ("dependencias", textos::XCODE_DEPENDENCIAS),
];

/// Lo que la tarea que vive en `casa` ha intentado y no se puede hacer encerrado, para contárselo a la persona. La marca la deja
/// un guion que corre dentro: solo se mira si está, y el texto es siempre de Brida.
#[must_use]
pub fn limites(casa: &Path, idioma: &str) -> Vec<(&'static str, String)> {
    LIMITES
        .iter()
        .filter(|(nombre, _)| {
            fs::symlink_metadata(casa.join(format!(".brida/limite-{nombre}"))).is_ok()
        })
        .map(|(nombre, frase)| (*nombre, frase.en(idioma, &[])))
        .collect()
}

/// Las que bajan cosas de internet y se callan por qué no pudieron: `pnpm` solo dice «tunnel error: unsuccessful», y `git`,
/// que es también con el que Swift trae los paquetes, «response 403».
const DESCARGAN: [&str; 13] = [
    "git", "curl", "npm", "npx", "pnpm", "pnpx", "yarn", "bun", "bunx", "uv", "uvx", "pip3",
    "cargo",
];

/// Llama al programa y, si falla, enseña lo que Brida no ha dejado pasar mientras tanto.
const CON_MOTIVO: &str = r#"#!/bin/sh
# Brida: si no hay salida a internet, dice por qué.
brida=${0%/bin/*}
antes=$(wc -c < "$brida/internet.txt")
"$brida/programas/${0##*/}" "$@"
codigo=$?
[ "$codigo" -eq 0 ] || tail -c "+$((antes + 1))" "$brida/internet.txt" | sort -u >&2
exit "$codigo"
"#;

/// Las herramientas de una tarea: lo que ha encontrado en la carpeta de la persona y dónde se las deja.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Herramientas {
    /// Lo que puede leer la tarea.
    pub lectura: Vec<PathBuf>,
    /// Con qué nombre se llama a cada una y dónde está de verdad.
    enlaces: Vec<(&'static str, PathBuf)>,
    /// Los navegadores de Playwright.
    navegadores: Vec<PathBuf>,
}

/// Las carpetas de la persona que hacen falta para compilar y probar, para un programa que no las busca él.
pub(crate) fn de_la_persona(entorno: &Entorno) -> Vec<PathBuf> {
    let Ok(persona) = Path::new(entorno.home_canonico()).canonicalize() else {
        return Vec::new();
    };
    let rustup = entorno
        .var_no_vacia("RUSTUP_HOME")
        .map_or_else(|| persona.join(".rustup"), PathBuf::from);
    buscar(entorno.var("PATH").unwrap_or(""), &persona, &rustup).lectura
}

/// Busca las herramientas de `persona`, su carpeta, en `path` y en sus sitios de costumbre. `rustup` es donde están las
/// versiones de Rust.
#[must_use]
pub fn buscar(path: &str, persona: &Path, rustup: &Path) -> Herramientas {
    let carpetas: Vec<PathBuf> = path
        .split(':')
        .filter(|c| c.starts_with('/'))
        .map(PathBuf::from)
        .chain(CARPETAS.iter().map(|c| persona.join(c)))
        .collect();
    let mut halladas = Herramientas::default();
    for nombre in NOMBRES {
        let Some(real) = carpetas
            .iter()
            .map(|c| c.join(nombre))
            .find(|r| es_ejecutable(r))
            .and_then(|r| r.canonicalize().ok())
        else {
            continue;
        };
        let de_la_persona = real.starts_with(persona);
        if de_la_persona {
            halladas.leer(raiz(&real, persona));
        }
        if de_la_persona || DESCARGAN.contains(&nombre) {
            halladas.enlaces.push((nombre, real));
        }
    }
    for dato in DATOS
        .iter()
        .map(|d| persona.join(d))
        .chain(["toolchains", "settings.toml"].map(|d| rustup.join(d)))
    {
        if let Ok(real) = dato.canonicalize() {
            halladas.leer(real);
        }
    }
    let navegadores = fs::read_dir(persona.join(NAVEGADORES));
    for navegador in navegadores.into_iter().flatten().flatten() {
        let nombre = navegador.file_name();
        let sirve = ["chromium", "ffmpeg"]
            .iter()
            .any(|n| nombre.to_string_lossy().starts_with(n));
        if sirve && let Ok(real) = navegador.path().canonicalize() {
            halladas.leer(real.clone());
            halladas.navegadores.push(real);
        }
    }
    halladas
}

/// Lo que hay que leer para que funcione el programa `real`: la carpeta de su versión, si es suya, y si no, solo el programa.
#[must_use]
pub fn raiz(real: &Path, persona: &Path) -> PathBuf {
    // Un programa de npm necesita los paquetes que tiene al lado. Lo que haya junto a `node_modules` puede ser un proyecto de
    // la persona: solo se abre en la instalación global de Bun, que además necesita ver su propia carpeta.
    let paquetes = real.ancestors().filter(|r| r.ends_with("node_modules"));
    if let Some(paquetes) = paquetes.last() {
        let global = persona.join(GLOBAL_DE_BUN);
        return if paquetes.starts_with(&global) {
            global
        } else {
            paquetes.to_path_buf()
        };
    }
    let carpeta = real.parent().unwrap_or(real);
    let candidata = if carpeta.ends_with("bin") {
        carpeta.parent().unwrap_or(carpeta)
    } else {
        carpeta
    };
    // `~/.cargo`, `~/.local` o `~/bin` no son de una herramienta: ahí conviven muchas, y también claves.
    let honda = candidata
        .strip_prefix(persona)
        .is_ok_and(|dentro| dentro.components().count() >= 3);
    if honda { candidata } else { real }.to_path_buf()
}

impl Herramientas {
    fn leer(&mut self, ruta: PathBuf) {
        if !self.lectura.contains(&ruta) {
            self.lectura.push(ruta);
        }
    }

    /// Deja en `donde` las herramientas de la tarea, que ella puede leer y no cambiar, y en su `casa`, lo imprescindible.
    ///
    /// `casa` es del agente: entre una vez y otra ha podido poner enlaces que lleven a la carpeta de la persona, y esto corre
    /// fuera del recinto. Ahí no se sigue ninguno ni se borra nada.
    ///
    /// # Errors
    ///
    /// `Io` si no se puede escribir en `donde` o en `casa`.
    pub fn preparar(&self, donde: &Path, casa: &Path, idioma: &str) -> io::Result<()> {
        match fs::remove_dir_all(donde) {
            Err(fallo) if fallo.kind() != io::ErrorKind::NotFound => return Err(fallo),
            _ => {}
        }
        let (bin, programas) = (bin(donde), donde.join("programas"));
        fs::create_dir_all(&bin)?;
        fs::create_dir_all(&programas)?;
        fs::write(motivos(donde), "")?;
        for (nombre, real) in &self.enlaces {
            // Se llaman por su nombre: `cargo` es `rustup`, que mira cómo lo han llamado.
            if DESCARGAN.contains(nombre) {
                symlink(real, programas.join(nombre))?;
                guion(&bin.join(nombre), CON_MOTIVO)?;
            } else {
                symlink(real, bin.join(nombre))?;
            }
        }
        for (nombre, texto) in [
            ("swift", SWIFT),
            ("xcodebuild", XCODEBUILD),
            ("xcrun", XCRUN),
        ] {
            guion(&bin.join(nombre), texto)?;
        }
        let limites = donde.join("limites");
        fs::create_dir_all(&limites)?;
        for (nombre, frase) in LIMITES {
            fs::write(
                limites.join(nombre),
                format!("Brida: {}\n", frase.en(idioma, &[])),
            )?;
        }

        if let Some(cache) = carpeta_sin_enlaces(casa, NAVEGADORES)? {
            for real in &self.navegadores {
                let Some(nombre) = real.file_name() else {
                    continue;
                };
                crear_si_falta(symlink(real, cache.join(nombre)))?;
            }
        }
        // Un terminal de entrada rehace el PATH y pone delante las del sistema.
        let perfil = format!("export PATH=\"{}:$PATH\"\n", bin.display());
        for (archivo, contenido) in [
            (".zprofile", perfil.as_str()),
            (".bash_profile", &perfil),
            (".profile", &perfil),
            (
                ".gitconfig",
                "[user]\n\tname = Brida\n\temail = brida@localhost\n[init]\n\tdefaultBranch = main\n",
            ),
        ] {
            // `create_new` no sigue enlaces.
            let nuevo = fs::File::create_new(casa.join(archivo));
            crear_si_falta(nuevo.and_then(|mut a| a.write_all(contenido.as_bytes())))?;
        }
        Ok(())
    }
}

/// Algo que hay que hacer dentro del recinto justo antes de abrir el programa. Los archivos que use van a su lado, donde la tarea
/// los lee y no los cambia. Lo que tenga que escribir en su casa lo escribe el guion, encerrado: desde fuera habría que cuidarse
/// de los enlaces que haya puesto el agente.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Preparacion {
    /// Un guion de `sh` que acaba en `exec "$@"`.
    pub guion: &'static str,
    /// Su nombre y su contenido.
    pub archivos: Vec<(&'static str, String)>,
}

impl Preparacion {
    /// La deja en `donde` y dice cómo se llama a su guion.
    pub(crate) fn poner(&self, donde: &Path) -> io::Result<PathBuf> {
        let carpeta = donde.join("preparacion");
        fs::create_dir_all(&carpeta)?;
        for (nombre, contenido) in &self.archivos {
            fs::write(carpeta.join(nombre), contenido)?;
        }
        let abrir = carpeta.join("abrir");
        guion(&abrir, self.guion)?;
        Ok(abrir)
    }
}

/// Lo que va delante en el `PATH` de la tarea.
pub(crate) fn bin(donde: &Path) -> PathBuf {
    donde.join("bin")
}

/// Donde el paso apunta por qué no ha dejado salir.
pub(crate) fn motivos(donde: &Path) -> PathBuf {
    donde.join("internet.txt")
}

fn guion(ruta: &Path, texto: &str) -> io::Result<()> {
    fs::write(ruta, texto)?;
    fs::set_permissions(ruta, fs::Permissions::from_mode(0o755))
}

/// Que ya exista no es un fallo.
fn crear_si_falta(hecho: io::Result<()>) -> io::Result<()> {
    match hecho {
        Err(fallo) if fallo.kind() == io::ErrorKind::AlreadyExists => Ok(()),
        otro => otro,
    }
}

/// La carpeta `dentro` de `casa`, creada si falta. `None` si algún tramo no es una carpeta de verdad.
fn carpeta_sin_enlaces(casa: &Path, dentro: &str) -> io::Result<Option<PathBuf>> {
    let mut ruta = casa.to_path_buf();
    for tramo in Path::new(dentro) {
        ruta.push(tramo);
        crear_si_falta(fs::create_dir(&ruta))?;
        if !fs::symlink_metadata(&ruta)?.is_dir() {
            return Ok(None);
        }
    }
    Ok(Some(ruta))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn de_la_carpeta_personal_solo_se_abre_la_version_de_cada_herramienta() {
        let persona = Path::new("/Users/ana");
        for (real, abierta) in [
            (
                "/Users/ana/.nvm/versions/node/v24/bin/node",
                "/Users/ana/.nvm/versions/node/v24",
            ),
            (
                "/Users/ana/.cargo/bin/rustup",
                "/Users/ana/.cargo/bin/rustup",
            ),
            ("/Users/ana/.local/bin/uv", "/Users/ana/.local/bin/uv"),
            (
                "/Users/ana/.local/share/pnpm/pnpm",
                "/Users/ana/.local/share/pnpm",
            ),
            ("/Users/ana/bin/node", "/Users/ana/bin/node"),
            (
                "/Users/ana/.bun/install/global/node_modules/@a/b/node_modules/c/cli.js",
                "/Users/ana/.bun/install/global",
            ),
            ("/Users/ana/node", "/Users/ana/node"),
            (
                "/Users/ana/Library/Mobile Documents/web/node_modules/a/cli.js",
                "/Users/ana/Library/Mobile Documents/web/node_modules",
            ),
            (
                "/Users/ana/web/tienda/app/node_modules/a/cli.js",
                "/Users/ana/web/tienda/app/node_modules",
            ),
        ] {
            assert_eq!(raiz(Path::new(real), persona), Path::new(abierta), "{real}");
        }
    }

    /// La casa es del agente: lo que haya puesto ahí no puede llevar al cuidador, que no está encerrado, a otra carpeta.
    #[test]
    fn lo_que_deja_el_agente_en_su_casa_no_saca_al_cuidador_de_ella() {
        let raiz = std::env::temp_dir().join(format!("brida-casa-{}", std::process::id()));
        let (persona, casa, donde) = (raiz.join("persona"), raiz.join("casa"), raiz.join("h"));
        fs::create_dir_all(persona.join("Caches")).expect("persona");
        fs::create_dir_all(&casa).expect("casa");
        fs::write(persona.join("zprofile"), "suyo").expect("archivo");
        symlink(persona.join("zprofile"), casa.join(".zprofile")).expect("enlace");
        symlink(persona.join("nuevo"), casa.join(".profile")).expect("enlace");
        symlink(&persona, casa.join("Library")).expect("enlace");

        let halladas = Herramientas {
            navegadores: vec![PathBuf::from("/navegador")],
            ..Herramientas::default()
        };
        halladas.preparar(&donde, &casa, "es").expect("preparar");
        halladas.preparar(&donde, &casa, "es").expect("dos veces");
        let suyo = fs::read_to_string(persona.join("zprofile")).expect("leer");
        assert_eq!(suyo, "suyo", "ha escrito por un enlace");
        assert!(!persona.join("nuevo").exists(), "ha creado por un enlace");
        let caches = fs::read_dir(persona.join("Caches")).expect("leer").count();
        assert_eq!(caches, 0, "ha entrado por un enlace");
        assert!(casa.join(".bash_profile").is_file(), "no prepara la casa");
        fs::remove_dir_all(&raiz).expect("borrar");
    }

    #[test]
    fn si_una_descarga_falla_se_dice_lo_que_no_ha_dejado_pasar_brida() {
        let raiz = std::env::temp_dir().join(format!("brida-motivo-{}", std::process::id()));
        fs::create_dir_all(&raiz).expect("carpeta");
        let falsa = raiz.join("falsa");
        guion(
            &falsa,
            "#!/bin/sh\necho \"${0##*/} $*\"\necho \"Brida: no a npm\" >> \"$MOTIVOS\"\nexit \"$1\"\n",
        )
        .expect("guion");
        let donde = raiz.join("h");
        let halladas = Herramientas {
            enlaces: vec![("cargo", falsa)],
            ..Herramientas::default()
        };
        halladas.preparar(&donde, &raiz, "es").expect("preparar");
        fs::write(motivos(&donde), "Brida: de antes\n").expect("motivo viejo");
        let llama = |codigo: &str| {
            std::process::Command::new(bin(&donde).join("cargo"))
                .arg(codigo)
                .env("MOTIVOS", motivos(&donde))
                .output()
                .expect("se lanza")
        };
        let mal = llama("3");
        assert_eq!(mal.status.code(), Some(3), "cambia el código");
        assert_eq!(
            mal.stdout, b"cargo 3\n",
            "pierde el nombre o los argumentos"
        );
        assert_eq!(String::from_utf8_lossy(&mal.stderr), "Brida: no a npm\n");
        assert_eq!(llama("0").stderr, b"", "habla aunque vaya bien");
        fs::remove_dir_all(&raiz).expect("borrar");
    }
}
