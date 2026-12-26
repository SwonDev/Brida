//! Claude Code y Codex, con la cuenta de la persona: dónde están, si tienen su sesión abierta y con qué se abren.
//!
//! Son los programas de la persona, tal como los tiene. Brida les pide que le avisen de lo que hacen con lo que ellos mismos ofrecen para
//! eso, solo en la sesión que abre: ni sus archivos ni sus ajustes cambian. Si hay una sesión abierta se lo pregunta al programa, y de lo
//! que contesta solo mira si es que sí. No sabe de quién es la cuenta.

use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use brida_agentes::programa::Programa;
use brida_agentes::tareas::PorAbrir;
use brida_nucleo::util::{self, es_ejecutable};
use brida_nucleo::{Entorno, Error, RutasBrida};
use serde_json::{Value, json};
use sha2::{Digest as _, Sha256};

use crate::secreto::Secreto;
use crate::{canal, recados, textos};

/// Dónde suelen estar, por si no se conoce el `PATH` del terminal de la persona.
const DE_LA_PERSONA: [&str; 8] = [
    ".local/bin",
    ".claude/local",
    "Library/pnpm",
    "Library/pnpm/bin",
    ".bun/bin",
    ".volta/bin",
    ".npm-global/bin",
    ".cargo/bin",
];
const DE_TODOS: [&str; 2] = ["/opt/homebrew/bin", "/usr/local/bin"];
/// Dónde tiene la persona la configuración de cada uno, si la ha cambiado de sitio: sin ellas trabajarían con otra cuenta.
pub(crate) const DE_CONFIGURACION: [&str; 2] = ["CLAUDE_CONFIG_DIR", "CODEX_HOME"];
/// Las variables con las que se abren, además de esas. Ninguna clave pasa por aquí.
const SUYAS: [&str; 16] = [
    "HOME",
    "PATH",
    "USER",
    "LOGNAME",
    "SHELL",
    "TMPDIR",
    "LANG",
    "TZ",
    "TERM",
    "TERM_PROGRAM",
    "TERM_PROGRAM_VERSION",
    "COLORTERM",
    "KITTY_WINDOW_ID",
    "KITTY_PID",
    "COLUMNS",
    "LINES",
];
/// Dónde recibe Codex la clave de la puerta de su tarea. En sus argumentos solo va el nombre.
const VARIABLE_CLAVE: &str = "BRIDA_PUERTA";
/// Lo que se da a cada uno para contestar.
const PLAZO: Duration = Duration::from_secs(10);
/// Lo que se da a la orden que apunta un aviso, en segundos. Codex no admite más de tres cuando se le interrumpe.
const PLAZO_AVISO: u64 = 10;
const PLAZO_INTERRUMPIR: u64 = 3;

/// Lo que se escucha de Claude Code, con las herramientas a las que se limita cada aviso.
const DE_CLAUDE: [(&str, Option<&str>); 10] = [
    ("SessionStart", None),
    ("UserPromptSubmit", None),
    ("PreToolUse", Some("AskUserQuestion|ExitPlanMode")),
    ("PostToolUse", None),
    ("PostToolUseFailure", None),
    ("PermissionRequest", None),
    ("Notification", None),
    ("Stop", None),
    ("StopFailure", None),
    ("Interrupt", None),
];
/// Lo que se escucha de Codex, y cómo llama él a cada uno en sus permisos.
const DE_CODEX: [(&str, &str); 8] = [
    ("SessionStart", "session_start"),
    ("UserPromptSubmit", "user_prompt_submit"),
    ("PreModelRequest", "pre_model_request"),
    ("PostModelRequest", "post_model_request"),
    ("PostToolUse", "post_tool_use"),
    ("PermissionRequest", "permission_request"),
    ("Stop", "stop"),
    ("Interrupt", "interrupt"),
];

/// Las carpetas comunes del Mac, salvo en unas pruebas: ahí están los programas de verdad.
pub(crate) fn de_todos(rutas: &RutasBrida) -> &'static [&'static str] {
    if rutas.aislado() { &[] } else { &DE_TODOS }
}

/// El que usa la persona: primero el de su terminal y después donde se suelen instalar.
pub(crate) fn localizar(
    programa: Programa,
    entorno: &Entorno,
    de_todos: &[&str],
) -> Option<PathBuf> {
    let camino = entorno.var("PATH").unwrap_or("");
    // La que tendrá al abrirse, y no la que macOS tiene apuntada: en unas pruebas la de verdad es otra, y ahí está el suyo.
    let casa = entorno.var_no_vacia("HOME").unwrap_or_default();
    let casa = Path::new(casa);
    camino
        .split(':')
        .filter(|carpeta| carpeta.starts_with('/'))
        .map(PathBuf::from)
        .chain(DE_LA_PERSONA.iter().map(|c| casa.join(c)))
        .filter(|carpeta| carpeta.is_absolute())
        .chain(de_todos.iter().map(PathBuf::from))
        .map(|carpeta| carpeta.join(programa.orden()))
        .find(|ruta| es_ejecutable(ruta))
}

/// El entorno con el que se abren: el del terminal de la persona, sin nada de Brida.
pub(crate) fn entorno(de: &Entorno) -> Vec<(String, String)> {
    de.variables()
        .iter()
        .filter(|(nombre, _)| {
            let nombre = nombre.as_str();
            SUYAS.contains(&nombre)
                || DE_CONFIGURACION.contains(&nombre)
                || nombre.starts_with("LC_")
        })
        .map(|(nombre, valor)| (nombre.clone(), valor.clone()))
        .collect()
}

/// Lo que se sabe de uno que está en este Mac.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Instalado {
    pub(crate) ruta: PathBuf,
    pub(crate) version: Option<String>,
    /// Si tiene la sesión abierta. Nada si no contesta.
    pub(crate) sesion: Option<bool>,
}

/// Mira si está y se lo pregunta.
pub(crate) fn mirar(
    programa: Programa,
    entorno_: &Entorno,
    de_todos: &[&str],
) -> Option<Instalado> {
    let ruta = localizar(programa, entorno_, de_todos)?;
    let estado: &[&str] = match programa {
        Programa::Claude => &["auth", "status"],
        _ => &["login", "status"],
    };
    let suyas = entorno(entorno_);
    let version = preguntar(&ruta, &["--version"], &suyas, Stdio::piped())
        .filter(|(bien, _)| *bien)
        .and_then(|(_, dicho)| version(&dicho));
    let sesion = preguntar(&ruta, estado, &suyas, Stdio::null()).map(|(bien, _)| bien);
    Some(Instalado {
        ruta,
        version,
        sesion,
    })
}

/// La primera palabra que parece una versión.
fn version(dicho: &str) -> Option<String> {
    let numero = |p: &&str| {
        p.starts_with(|c: char| c.is_ascii_digit())
            && p.contains('.')
            && p.len() <= 32
            && p.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b".-+".contains(&b))
    };
    dicho.split_whitespace().find(numero).map(str::to_owned)
}

/// Ejecuta el programa y dice si ha acabado bien. Lo que escribe va a `salida`, y se devuelve si es una tubería.
fn preguntar(
    ruta: &Path,
    argumentos: &[&str],
    entorno: &[(String, String)],
    salida: Stdio,
) -> Option<(bool, String)> {
    let mut hijo = Command::new(ruta)
        .args(argumentos)
        .env_clear()
        .envs(entorno.iter().map(|(n, v)| (n, v)))
        .current_dir("/")
        .stdin(Stdio::null())
        .stdout(salida)
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let limite = Instant::now() + PLAZO;
    let bien = loop {
        match hijo.try_wait().ok()? {
            Some(estado) => break estado.success(),
            None if Instant::now() >= limite => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                return None;
            }
            None => thread::sleep(Duration::from_millis(20)),
        }
    };
    let mut dicho = Vec::new();
    if let Some(salida) = hijo.stdout.take() {
        // Ya ha acabado: queda lo que cupo en la tubería, y una versión cabe de sobra.
        use std::io::Read as _;
        let _ = salida.take(4_096).read_to_end(&mut dicho);
    }
    Some((bien, String::from_utf8_lossy(&dicho).into_owned()))
}

/// Con qué avisa: este mismo `brida` y la carpeta donde se apunta.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Avisos<'a> {
    pub(crate) brida: &'a Path,
    pub(crate) carpeta: &'a Path,
}

impl Avisos<'_> {
    fn argumentos(self, programa: Programa) -> [String; 4] {
        [
            "agentes".to_owned(),
            "aviso".to_owned(),
            programa.orden().to_owned(),
            self.carpeta.to_string_lossy().into_owned(),
        ]
    }

    /// Los de Claude Code, para sus ajustes de esta sesión. Van sin consola: nada de la ruta se interpreta.
    fn de_claude(self) -> Value {
        let orden = json!({
            "type": "command",
            "command": self.brida.to_string_lossy(),
            "args": self.argumentos(Programa::Claude),
            "timeout": PLAZO_AVISO,
        });
        let avisos = DE_CLAUDE.map(|(aviso, solo)| {
            let mut grupo = json!({ "hooks": [orden] });
            if let Some(solo) = solo {
                grupo["matcher"] = json!(solo);
            }
            (aviso.to_owned(), json!([grupo]))
        });
        Value::Object(avisos.into_iter().collect())
    }

    /// Los de Codex, como ajustes de esta sesión.
    ///
    /// Codex no ejecuta ninguno que nadie haya dado por bueno. Los de Brida van con su huella en la misma sesión: así valen esos y
    /// solo esos. Los que traiga el proyecto siguen pidiendo permiso a la persona. Si una versión nueva la calcula de otra manera,
    /// Codex pregunta por ellos y, mientras, de la tarea se sabe menos.
    fn de_codex(self) -> Vec<String> {
        let palabras = [self.brida.to_string_lossy().into_owned()]
            .into_iter()
            .chain(self.argumentos(Programa::Codex));
        let orden: Vec<String> = palabras.map(|p| entre_comillas(&p)).collect();
        let orden = orden.join(" ");
        let mut ajustes = Vec::new();
        let mut buenos = Vec::new();
        for (aviso, suyo) in DE_CODEX {
            let plazo = if aviso == "Interrupt" {
                PLAZO_INTERRUMPIR
            } else {
                PLAZO_AVISO
            };
            ajustes.push(format!(
                "hooks.{aviso}=[{{hooks=[{{type=\"command\",command={},timeout={plazo}}}]}}]",
                toml(&orden)
            ));
            buenos.push(format!(
                "{}={{trusted_hash=\"{}\"}}",
                toml(&format!("/<session-flags>/config.toml:{suyo}:0:0")),
                huella(suyo, &orden, plazo)
            ));
        }
        ajustes.push(format!("hooks.state={{{}}}", buenos.join(",")));
        ajustes
    }
}

/// Lo que resume Codex de un aviso para saber si es el que se dio por bueno: sus datos en JSON, con las claves en orden.
fn huella(aviso: &str, orden: &str, plazo: u64) -> String {
    let datos = format!(
        r#"{{"event_name":{},"hooks":[{{"async":false,"command":{},"timeout":{plazo},"type":"command"}}]}}"#,
        json!(aviso),
        json!(orden)
    );
    let resumen = Sha256::digest(datos.as_bytes());
    resumen
        .iter()
        .fold("sha256:".to_owned(), |mut texto, byte| {
            let _ = write!(texto, "{byte:02x}");
            texto
        })
}

/// Una cadena de TOML. Las que escribe JSON lo son.
fn toml(texto: &str) -> String {
    json!(texto).to_string()
}

/// Una palabra para la consola, tal cual.
fn entre_comillas(palabra: &str) -> String {
    format!("'{}'", palabra.replace('\'', r"'\''"))
}

/// El recinto de Claude Code y lo que se le pide de más en una tarea. Lo que ejecuta solo puede escribir en la copia, y lo que lee por su
/// cuenta no sale de ella; `legibles` son las herramientas de la persona que necesita para compilar. Cuando su cuenta no da para más se
/// queda quieto: seguir solo cuando vuelva a dar lo decide la persona.
///
/// Lo encerrado no pregunta. Lo que quiera ejecutar fuera, siempre: esa regla gana a lo que la persona le deje hacer en otros sitios.
fn ajustes_de_claude(avisos: Avisos<'_>, legibles: &[PathBuf]) -> Value {
    json!({
        "hooks": avisos.de_claude(),
        "autoContinueAtUsageLimit": false,
        "permissions": { "blockReadsOutsideWorkingDirectories": true, "ask": ["Bash"] },
        "sandbox": {
            "enabled": true,
            "failIfUnavailable": true,
            "autoAllowBashIfSandboxed": true,
            "filesystem": { "allowRead": legibles },
        },
    })
}

/// Los servidores de herramientas de una tarea de Claude Code, junto a su copia: ahí no llega lo que él ejecuta encerrado.
fn servidores(copia: &Path) -> PathBuf {
    copia.join("puerta.json")
}

/// Le da a `programa` la clave de la puerta de su tarea. Claude Code la lee de un archivo que solo abre la persona, y Codex, de su
/// entorno. Devuelve las variables que hay que añadirle.
pub(crate) fn dar_clave(
    programa: Programa,
    copia: &Path,
    puerto: u16,
    secreto: &Secreto,
) -> Result<Vec<(String, String)>, Error> {
    if programa == Programa::Codex {
        return Ok(vec![(
            VARIABLE_CLAVE.to_owned(),
            secreto.valor().to_owned(),
        )]);
    }
    let datos = json!({ "mcpServers": { "brida": {
        "type": "http",
        "url": puerta(puerto),
        "headers": { "Authorization": format!("Bearer {}", secreto.valor()) },
    } } });
    util::guardar_json(&servidores(copia), &datos, Some(0o600))?;
    Ok(Vec::new())
}

/// La clave ya no vale. Que no se pueda borrar no cambia nada: su puerta está cerrada y la siguiente tendrá otra.
pub(crate) fn quitar_clave(copia: &Path) {
    let _ = std::fs::remove_file(servidores(copia));
}

fn puerta(puerto: u16) -> String {
    format!("http://127.0.0.1:{puerto}{}", canal::RUTA)
}

/// Una tarea que se abre con la cuenta de la persona.
pub(crate) struct DeTarea<'a> {
    /// Su identificador, que es también el de la conversación si el programa deja elegirlo.
    pub(crate) id: &'a str,
    pub(crate) pedido: &'a PorAbrir,
    pub(crate) avisos: Avisos<'a>,
    /// Carpetas de herramientas de la persona.
    pub(crate) legibles: &'a [PathBuf],
    /// El puerto donde habla con Brida.
    pub(crate) puerto: u16,
    pub(crate) idioma: &'a str,
}

/// Los argumentos de una tarea en su copia. Cada uno va en su propio recinto, y para salir de él pregunta en su terminal.
pub(crate) fn argumentos_de_tarea(tarea: &DeTarea<'_>) -> Vec<String> {
    let DeTarea { id, pedido, .. } = *tarea;
    let instrucciones = textos::INSTRUCCIONES_DE_CUENTA.en(tarea.idioma, &[]);
    let mut encargo = recados::al_abrir(pedido, &[], tarea.idioma);
    let sigue = pedido.conversacion.as_deref();
    let mut argumentos: Vec<String> = Vec::new();
    if pedido.programa == Programa::Codex {
        if sigue.is_some() {
            argumentos.push("resume".to_owned());
        } else {
            encargo = format!("{instrucciones}\n\n{encargo}");
        }
        argumentos.extend(
            [
                "--no-daemon",
                "--sandbox=workspace-write",
                "--ask-for-approval=on-request",
            ]
            .map(str::to_owned),
        );
        let mut ajustes = tarea.avisos.de_codex();
        ajustes.extend([
            // Quien da un permiso es la persona, y no otro modelo por ella.
            "approvals_reviewer=\"user\"".to_owned(),
            "sandbox_workspace_write.network_access=false".to_owned(),
            format!(
                "mcp_servers.brida={{url={},bearer_token_env_var={},\
 default_tools_approval_mode=\"approve\"}}",
                toml(&puerta(tarea.puerto)),
                toml(VARIABLE_CLAVE)
            ),
        ]);
        poner_ajustes(&mut argumentos, ajustes);
        argumentos.extend(sigue.map(str::to_owned));
    } else {
        let ajustes = ajustes_de_claude(tarea.avisos, tarea.legibles);
        let servidores = servidores(tarea.avisos.carpeta);
        argumentos.extend([
            format!("--settings={ajustes}"),
            format!("--mcp-config={}", servidores.display()),
            "--allowedTools=mcp__brida".to_owned(),
            "--permission-mode=acceptEdits".to_owned(),
            format!("--append-system-prompt={instrucciones}"),
            sigue.map_or_else(
                || format!("--session-id={id}"),
                |suya| format!("--resume={suya}"),
            ),
        ]);
    }
    con_encargo(argumentos, &encargo)
}

/// Una sesión en la carpeta de la persona, sin copia.
pub(crate) struct DeSesion<'a> {
    pub(crate) programa: Programa,
    pub(crate) id: &'a str,
    /// La conversación que retoma.
    pub(crate) sigue: Option<&'a str>,
    /// Que pida permiso antes de cambiar algo, diga lo que diga su configuración.
    pub(crate) pregunta: bool,
    pub(crate) encargo: &'a str,
    pub(crate) avisos: Avisos<'a>,
}

/// Los argumentos de una sesión: el programa de la persona, con sus ajustes.
pub(crate) fn argumentos_de_sesion(sesion: &DeSesion<'_>) -> Vec<String> {
    let DeSesion {
        programa,
        id,
        sigue,
        pregunta,
        encargo,
        avisos,
    } = *sesion;
    let mut argumentos: Vec<String> = Vec::new();
    if programa == Programa::Codex {
        argumentos.extend(sigue.map(|_| "resume".to_owned()));
        argumentos.push("--no-daemon".to_owned());
        let mut ajustes = avisos.de_codex();
        if pregunta {
            argumentos.extend(
                ["--sandbox=read-only", "--ask-for-approval=on-request"].map(str::to_owned),
            );
            ajustes.push("approvals_reviewer=\"user\"".to_owned());
        }
        poner_ajustes(&mut argumentos, ajustes);
        argumentos.extend(sigue.map(str::to_owned));
    } else {
        let ajustes = json!({ "hooks": avisos.de_claude() });
        argumentos.push(format!("--settings={ajustes}"));
        if pregunta {
            argumentos.push("--permission-mode=default".to_owned());
        }
        argumentos.push(sigue.map_or_else(
            || format!("--session-id={id}"),
            |suya| format!("--resume={suya}"),
        ));
    }
    if encargo.trim().is_empty() {
        argumentos
    } else {
        con_encargo(argumentos, encargo)
    }
}

fn poner_ajustes(argumentos: &mut Vec<String>, ajustes: Vec<String>) {
    for ajuste in ajustes {
        argumentos.extend(["-c".to_owned(), ajuste]);
    }
}

/// Tras `--` nada es una opción. Con un espacio delante, «@algo» no se toma por un archivo ni «/algo» o «!algo» por una orden suya.
fn con_encargo(mut argumentos: Vec<String>, encargo: &str) -> Vec<String> {
    argumentos.push("--".to_owned());
    argumentos.push(if encargo.starts_with(['@', '/', '!', '#']) {
        format!(" {encargo}")
    } else {
        encargo.to_owned()
    });
    argumentos
}

#[cfg(test)]
mod tests {
    use super::*;

    fn avisos() -> Avisos<'static> {
        Avisos {
            brida: Path::new("/Apps/Brida d'algo.app/brida"),
            carpeta: Path::new("/datos/copias/a1"),
        }
    }

    #[test]
    fn cada_aviso_llama_a_brida_con_su_carpeta() {
        let claude = avisos().de_claude();
        let orden = &claude["Stop"][0]["hooks"][0];
        assert_eq!(orden["command"], "/Apps/Brida d'algo.app/brida");
        assert_eq!(
            orden["args"],
            json!(["agentes", "aviso", "claude", "/datos/copias/a1"])
        );
        assert_eq!(
            claude["PreToolUse"][0]["matcher"],
            "AskUserQuestion|ExitPlanMode"
        );
        let codex = avisos().de_codex();
        assert_eq!(codex.len(), DE_CODEX.len() + 1);
        let orden = r#"command="'/Apps/Brida d'\\''algo.app/brida' 'agentes' 'aviso' 'codex' '/datos/copias/a1'""#;
        assert!(codex[0].contains(orden), "{}", codex[0]);
    }

    /// Solo valen los de Brida: nada que quite a Codex sus preguntas por los de los demás.
    #[test]
    fn no_se_le_quita_a_codex_ninguna_pregunta() {
        let todo = avisos().de_codex().join("\n");
        for (_, suyo) in DE_CODEX {
            let clave =
                format!("\"/<session-flags>/config.toml:{suyo}:0:0\"={{trusted_hash=\"sha256:");
            assert!(todo.contains(&clave), "{todo}");
        }
        assert!(!todo.contains("bypass") && !todo.contains("trust_level"));
    }

    /// Con un `Bash(*)` permitido de antes saldría del recinto sin que nadie lo viera.
    #[test]
    fn claude_no_sale_de_su_recinto_sin_preguntar() {
        let ajustes = ajustes_de_claude(avisos(), &[]);
        let recinto = &ajustes["sandbox"];
        assert_eq!(ajustes["permissions"]["ask"], json!(["Bash"]));
        assert_eq!(recinto["autoAllowBashIfSandboxed"], true);
        assert_eq!(
            (&recinto["enabled"], &recinto["failIfUnavailable"]),
            (&json!(true), &json!(true))
        );
    }

    /// Calculada aparte con lo que serializa `NormalizedHookIdentity` de Codex 0.180.
    #[test]
    fn la_huella_es_la_que_calcula_codex() {
        assert_eq!(
            huella("stop", "'/b' 'x'", 10),
            "sha256:ea378969c8c6e92bac8aa75f16d4d46eec021625c5a3ef737fb3502cbf665a49"
        );
    }

    /// Unas pruebas con otra carpeta personal no pueden llegar al programa de la persona, que tiene su cuenta.
    #[test]
    fn solo_se_busca_donde_dice_el_entorno() {
        let base = std::env::temp_dir().join(format!("brida-propios-{}", std::process::id()));
        let bin = base.join("casa/.local/bin");
        std::fs::create_dir_all(&bin).expect("carpeta");
        let con = |casa: &str| {
            let variables = [("HOME", casa), ("PATH", "/usr/bin:.:")];
            let variables = variables.map(|(n, v)| (n.to_owned(), v.to_owned()));
            // La de la cuenta sí lo tiene, y no se mira.
            Entorno::nuevo(
                variables.into_iter().collect(),
                base.join("casa").to_string_lossy(),
            )
        };
        let suyo = bin.join("claude");
        std::fs::write(&suyo, "#!/bin/sh\n").expect("programa");
        let modo = std::os::unix::fs::PermissionsExt::from_mode(0o755);
        std::fs::set_permissions(&suyo, modo).expect("permiso");
        let otra = base.join("otra").to_string_lossy().into_owned();
        assert_eq!(localizar(Programa::Claude, &con(&otra), &[]), None);
        assert_eq!(localizar(Programa::Claude, &con(""), &[]), None);
        let casa = base.join("casa").to_string_lossy().into_owned();
        assert_eq!(localizar(Programa::Claude, &con(&casa), &[]), Some(suyo));
        std::fs::remove_dir_all(&base).expect("se quita");
    }

    #[test]
    fn de_lo_que_contesta_solo_se_queda_la_version() {
        assert_eq!(version("2.1.358 (Claude Code)").as_deref(), Some("2.1.358"));
        assert_eq!(version("codex-cli 0.180.0\n").as_deref(), Some("0.180.0"));
        assert_eq!(version("no hay ninguna"), None);
    }

    #[test]
    fn un_encargo_no_puede_ser_una_opcion_ni_una_orden_del_programa() {
        for encargo in ["@a", "/clear", "!rm", "#x"] {
            let puesto = con_encargo(Vec::new(), encargo);
            assert_eq!(puesto, ["--".to_owned(), format!(" {encargo}")]);
        }
        assert_eq!(con_encargo(Vec::new(), "--yolo"), ["--", "--yolo"]);
    }
}
