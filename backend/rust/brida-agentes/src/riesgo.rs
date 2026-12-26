//! «Mira antes de aceptar»: lo que se ejecuta solo, las claves y lo que no se ve.
//!
//! No dice que algo sea malo. Señala lo que hay que leer, porque al llevarlo a la carpeta sale del recinto.

use serde_json::{Value, json};

/// Algo que conviene mirar, y en qué línea si se sabe.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Aviso {
    pub(crate) codigo: &'static str,
    pub(crate) linea: Option<u64>,
}

impl Aviso {
    pub(crate) fn json(&self) -> Value {
        json!({ "codigo": self.codigo, "linea": self.linea })
    }

    fn de(codigo: &'static str) -> Self {
        Self {
            codigo,
            linea: None,
        }
    }
}

/// Los que se dan como mucho de un archivo.
const TOPE: usize = 20;

/// Lo que hace especial a un archivo por dónde está y cómo se llama.
pub(crate) fn por_la_ruta(ruta: &str) -> Option<Aviso> {
    let ruta = ruta.to_lowercase();
    let nombre = ruta.rsplit('/').next().unwrap_or(&ruta);
    let en = |carpeta: &str| ruta.starts_with(carpeta) || ruta.contains(&format!("/{carpeta}"));
    let codigo = if en(".husky/")
        || en(".githooks/")
        || matches!(
            nombre,
            "lefthook.yml" | "lefthook.yaml" | ".pre-commit-config.yaml"
        ) {
        "ganchos"
    } else if en(".github/workflows/")
        || en(".github/actions/")
        || en(".circleci/")
        || matches!(
            nombre,
            ".gitlab-ci.yml" | "jenkinsfile" | "azure-pipelines.yml"
        )
    {
        "integracion"
    } else if en(".vscode/") || en(".idea/") || en(".zed/") || nombre.ends_with(".code-workspace") {
        "editor"
    } else if en(".claude/")
        || en(".codex/")
        || en(".omp/")
        || en(".cursor/")
        || en(".agents/")
        || matches!(
            nombre,
            "agents.md" | "claude.md" | "gemini.md" | ".mcp.json" | ".cursorrules"
        )
    {
        "agentes"
    } else if matches!(
        nombre,
        ".envrc" | "mise.toml" | ".mise.toml" | ".tool-versions"
    ) {
        "entorno"
    } else if matches!(
        nombre,
        "build.rs"
            | "setup.py"
            | "conftest.py"
            | "binding.gyp"
            | ".npmrc"
            | ".pnpmfile.cjs"
            | "package.swift"
    ) || nombre.ends_with(".podspec")
        || nombre.ends_with(".gemspec")
        || en(".cargo/")
    {
        "al_instalar"
    } else if matches!(nombre, ".gitattributes" | ".gitmodules" | ".gitconfig") {
        "ajustes_de_git"
    } else {
        return None;
    };
    Some(Aviso::de(codigo))
}

/// Las órdenes de `package.json` que corren al instalar.
const AL_INSTALAR: [&str; 8] = [
    "preinstall",
    "install",
    "postinstall",
    "prepare",
    "preprepare",
    "postprepare",
    "prepublish",
    "dependencies",
];

/// En un disco de Apple, `Package.json` también lo es.
pub(crate) fn es_paquete(ruta: &str) -> bool {
    ruta.rsplit('/')
        .next()
        .is_some_and(|n| n.eq_ignore_ascii_case("package.json"))
}

/// Las órdenes que correrían al instalar y no son las de antes. Uno que no se entiende también se avisa: quien lo instale
/// puede leerlo de otra manera.
pub(crate) fn al_instalar(antes: Option<&[u8]>, ahora: &[u8]) -> Vec<Aviso> {
    let leer = |bytes: &[u8]| {
        let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes);
        serde_json::from_slice::<Value>(bytes)
            .ok()
            .filter(Value::is_object)
    };
    let Some(ahora_leido) = leer(ahora) else {
        return vec![Aviso::de("al_instalar")];
    };
    let antes = antes.and_then(leer).unwrap_or_default();
    let texto = String::from_utf8_lossy(ahora);
    AL_INSTALAR
        .into_iter()
        .filter(|orden| {
            let suya = &ahora_leido["scripts"][*orden];
            !suya.is_null() && *suya != antes["scripts"][*orden]
        })
        .map(|orden| {
            let clave = format!("\"{orden}\"");
            let lineas = (1..).zip(texto.lines());
            // Si está escrita con otros caracteres, no se sabe en cuál.
            let linea = lineas
                .filter(|(_, l)| l.contains(&clave))
                .map(|(n, _)| n)
                .next();
            Aviso {
                codigo: "al_instalar",
                linea,
            }
        })
        .collect()
}

/// Lo que se ve en las líneas que se añaden.
pub(crate) fn por_las_lineas<'l>(nuevas: impl Iterator<Item = (u64, &'l str)>) -> Vec<Aviso> {
    let mut avisos: Vec<Aviso> = Vec::new();
    let mut empieza_choque = None;
    for (linea, texto) in nuevas {
        // Las dos versiones de una unión sin acabar, como las deja git. Hacen falta las dos marcas: una sola puede ser
        // el subrayado de un título.
        if texto.starts_with("<<<<<<< ") {
            empieza_choque = Some(linea);
        } else if texto.starts_with(">>>>>>> ")
            && let Some(linea) = empieza_choque.take()
        {
            avisos.push(Aviso {
                codigo: "sin_unir",
                linea: Some(linea),
            });
        }
        let mut poner = |codigo| {
            avisos.push(Aviso {
                codigo,
                linea: Some(linea),
            });
        };
        if tiene_clave(texto) {
            poner("clave");
        }
        if tiene_invisibles(texto) {
            poner("invisibles");
        }
        if tiene_letras_parecidas(texto) {
            avisos.push(Aviso {
                codigo: "letras_parecidas",
                linea: Some(linea),
            });
        }
        if avisos.len() >= TOPE {
            break;
        }
    }
    avisos
}

/// Cómo empiezan las claves de los servicios más usados, y lo largo que es lo que sigue.
const CLAVES: [(&str, usize); 12] = [
    ("AKIA", 16),
    ("ASIA", 16),
    ("ghp_", 36),
    ("gho_", 36),
    ("ghs_", 36),
    ("github_pat_", 40),
    ("glpat-", 20),
    ("hf_", 30),
    ("sk-", 32),
    ("sk_live_", 20),
    ("xoxb-", 20),
    ("AIza", 35),
];

fn tiene_clave(texto: &str) -> bool {
    if texto.contains("-----BEGIN ") && texto.contains("PRIVATE KEY") {
        return true;
    }
    CLAVES.iter().any(|(empieza, largo)| {
        texto.match_indices(empieza).any(|(en, _)| {
            let antes = texto.get(..en).and_then(|t| t.chars().next_back());
            let suelta = antes.is_none_or(|c| !c.is_ascii_alphanumeric());
            let sigue = texto
                .get(en + empieza.len()..)
                .unwrap_or("")
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
                .count();
            suelta && sigue >= *largo
        })
    })
}

/// Lo que engaña en el nombre de un archivo.
pub(crate) fn por_el_nombre(ruta: &str) -> impl Iterator<Item = Aviso> {
    let invisibles = tiene_invisibles(ruta) || ruta.chars().any(char::is_control);
    let parecidas = tiene_letras_parecidas(ruta);
    [(invisibles, "invisibles"), (parecidas, "letras_parecidas")]
        .into_iter()
        .filter(|(hay, _)| *hay)
        .map(|(_, codigo)| Aviso::de(codigo))
}

/// Letras cirílicas y griegas que se dibujan igual que una latina.
const GEMELAS: &str = "аеорсухіјѕһԁԛԝАВЕКМНОРСТУХІЈЅοναΑΒΕΖΗΙΚΜΝΟΡΤΥΧ";

/// Si hay letras que se hacen pasar por latinas: las que comparten palabra con ellas (`pаypal` con una «а» rusa no es
/// `paypal`) y las palabras hechas solo de ellas en una línea que no está en su alfabeto. Es el mismo criterio con el que
/// las marca la app.
fn tiene_letras_parecidas(texto: &str) -> bool {
    if texto.is_ascii() {
        return false;
    }
    let gemela = |c: char| GEMELAS.contains(c);
    let hay_latinas = texto.contains(|c: char| c.is_ascii_alphabetic());
    let hay_su_alfabeto = texto
        .contains(|c: char| matches!(c, '\u{370}'..='\u{52f}') && c.is_alphabetic() && !gemela(c));
    texto
        .split(|c: char| !c.is_alphanumeric() && c != '_')
        .any(|palabra| {
            let mezclada = palabra.contains(|c: char| c.is_ascii_alphabetic());
            let entera = palabra.chars().filter(|c| c.is_alphabetic()).all(gemela);
            palabra.contains(gemela) && (mezclada || (entera && hay_latinas && !hay_su_alfabeto))
        })
}

/// Caracteres que cambian el orden en que se lee una línea o que no se ven: el código no dice lo que parece. Es la misma
/// lista que escribe la app con su código al enseñar la línea.
fn tiene_invisibles(texto: &str) -> bool {
    let mut anterior = None;
    let mut letras = texto.chars().peekable();
    while let Some(c) = letras.next() {
        if es_invisible(c, anterior, letras.peek().copied()) {
            return true;
        }
        anterior = Some(c);
    }
    false
}

fn es_invisible(c: char, anterior: Option<char>, siguiente: Option<char>) -> bool {
    match c {
        // Unen letras de algunas escrituras y las partes de un emoji. Detrás de otra cosa no unen nada.
        '\u{200c}' | '\u{200d}' => !anterior.is_some_and(se_une),
        // Piden el dibujo en color o en negro de un símbolo, o de un número dentro de una tecla.
        '\u{fe0e}' | '\u{fe0f}' => !anterior.is_some_and(|a| match a {
            '0'..='9' | '#' | '*' => siguiente == Some('\u{20e3}'),
            _ => es_simbolo(a),
        }),
        '\u{ad}'
        | '\u{34f}'
        | '\u{61c}'
        | '\u{115f}'..='\u{1160}'
        | '\u{17b4}'..='\u{17b5}'
        | '\u{180b}'..='\u{180f}'
        | '\u{200b}'..='\u{200f}'
        | '\u{2028}'..='\u{202e}'
        | '\u{2060}'..='\u{206f}'
        | '\u{3164}'
        | '\u{fe00}'..='\u{fe0d}'
        | '\u{feff}'
        | '\u{ffa0}'
        | '\u{fff0}'..='\u{fffb}'
        | '\u{1bca0}'..='\u{1bca3}'
        | '\u{1d173}'..='\u{1d17a}'
        | '\u{e0000}'..='\u{e0fff}' => true,
        _ => false,
    }
}

/// Árabe, hebreo, las escrituras de la India y del sudeste de Asia, y los emojis.
fn se_une(c: char) -> bool {
    es_simbolo(c)
        || matches!(c,
            '\u{fe0f}'
            | '\u{590}'..='\u{dff}'
            | '\u{1000}'..='\u{109f}'
            | '\u{1780}'..='\u{17b3}'
            | '\u{17b6}'..='\u{17ff}'
            | '\u{1820}'..='\u{18af}'
            | '\u{a840}'..='\u{a8ff}'
            | '\u{fb1d}'..='\u{fdff}'
            | '\u{fe70}'..='\u{fefc}')
}

fn es_simbolo(c: char) -> bool {
    matches!(c, '©' | '®' | '\u{203c}' | '\u{2049}' | '\u{2122}'..='\u{3299}' | '\u{1f000}'..='\u{1faff}')
        && !matches!(c, '\u{3000}' | '\u{3164}')
}

/// Lo que se espera que no sea texto. De lo demás no se sabe qué es: puede ser un programa, o código con un carácter
/// puesto para que nadie lo lea.
pub(crate) fn se_espera_binario(ruta: &str) -> bool {
    const CONOCIDAS: [&str; 41] = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "ico",
        "icns", "psd", "pdf", "woff", "woff2", "ttf", "otf", "eot", "mp3", "m4a", "aac", "wav",
        "aif", "aiff", "ogg", "flac", "mp4", "m4v", "mov", "webm", "glb", "usdz", "ply", "car",
        "xlsx", "docx", "pptx", "numbers", "pages",
    ];
    ruta.rsplit('/')
        .next()
        .and_then(|nombre| nombre.rsplit_once('.'))
        .is_some_and(|(_, t)| CONOCIDAS.contains(&t.to_lowercase().as_str()))
}

#[cfg(test)]
mod pruebas {
    use super::{al_instalar, por_el_nombre, por_la_ruta, por_las_lineas};

    const NADA: [&str; 0] = [];

    fn codigos(lineas: &[&str]) -> Vec<&'static str> {
        por_las_lineas((1..).zip(lineas.iter().copied()))
            .iter()
            .map(|a| a.codigo)
            .collect()
    }

    #[test]
    fn conoce_los_archivos_que_se_ejecutan_solos() {
        for (ruta, codigo) in [
            (".husky/pre-commit", "ganchos"),
            (".github/workflows/ci.yml", "integracion"),
            ("web/.vscode/tasks.json", "editor"),
            ("AGENTS.md", "agentes"),
            ("sub/.claude/settings.json", "agentes"),
            (".envrc", "entorno"),
            ("crates/a/build.rs", "al_instalar"),
            (".gitattributes", "ajustes_de_git"),
        ] {
            assert_eq!(por_la_ruta(ruta).map(|a| a.codigo), Some(codigo), "{ruta}");
        }
        assert_eq!(por_la_ruta("src/main.rs"), None);
        assert_eq!(por_la_ruta("docs/github/workflows.md"), None);
    }

    #[test]
    fn ve_las_ordenes_al_instalar() {
        let antes = br#"{"scripts":{"test":"vitest","prepare":"husky"}}"#;
        let lineas = |ahora: &str| {
            let avisos = al_instalar(Some(antes), ahora.as_bytes());
            avisos.iter().map(|a| a.linea).collect::<Vec<_>>()
        };
        for (ahora, esperado) in [
            (r#"{"scripts":{"postinstall":"node x.js"}}"#, vec![Some(1)]),
            ("{\"scripts\": {\n\"postinstall\"\n: \"x\"}}", vec![Some(2)]),
            (r#"{"scripts":{"post\u0069nstall":"x"}}"#, vec![None]),
            (r#"{"scripts":{"prepare":"otra cosa"}}"#, vec![Some(1)]),
            ("{ no es json", vec![None]),
            (r#"["postinstall"]"#, vec![None]),
            (r#"{"scripts":{"prepare":"husky","test":"x"}}"#, vec![]),
            (r#"{"dependencies":{"a":"1"},"postinstall":"x"}"#, vec![]),
        ] {
            assert_eq!(lineas(ahora), esperado, "{ahora}");
        }
    }

    #[test]
    fn ve_claves_y_caracteres_que_no_se_ven() {
        // Partidas, para que quien busca claves en este repositorio no las tome por buenas.
        let clave = format!(
            "t = \"{}{}\"",
            "gh", "p_abcdefghijklmnopqrstuvwxyz0123456789"
        );
        assert_eq!(codigos(&[&clave]), ["clave"]);
        let privada = format!("-----BEGIN {} KEY-----", "RSA PRIVATE");
        assert_eq!(codigos(&[&privada]), ["clave"]);
        assert_eq!(codigos(&["if x {\u{202e} // }"]), ["invisibles"]);
        assert_eq!(
            codigos(&["<<<<<<< HEAD", "a", "=======", "b", ">>>>>>> otra"]),
            ["sin_unir"]
        );
        assert_eq!(codigos(&["Título", "=======", ">>>>>>> citado"]), NADA);
        assert_eq!(
            codigos(&["task-sk-corto", "👩\u{200d}💻", "میخواهم\u{200c}"]),
            NADA
        );
        for linea in [
            "const p\u{430}ypal = 1",
            "x_\u{430} = 1",
            "\u{430}1b",
            "\u{441}\u{43e}\u{440}\u{443}(x)",
        ] {
            assert_eq!(codigos(&[linea]), ["letras_parecidas"], "{linea}");
        }
        assert_eq!(
            codigos(&[
                "// Привет, мир",
                "let Δt = 2",
                "// λ y año",
                "// оса и copy"
            ]),
            NADA,
            "otro alfabeto, él solo, no se marca"
        );
        let nombre = |ruta| por_el_nombre(ruta).map(|a| a.codigo).collect::<Vec<_>>();
        assert_eq!(nombre("nota\u{202e}gnp.txt"), ["invisibles"]);
        assert_eq!(nombre("foto.png\n+9.txt"), ["invisibles"]);
        assert_eq!(nombre("año/été 👩\u{200d}💻.md"), NADA);
    }
}
