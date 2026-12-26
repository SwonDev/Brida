//! OMP en su propia casa: el modelo de la tarea, sin claves ni nada de la configuración de la persona.

use std::collections::BTreeSet;
use std::fs::File;
use std::io::Read as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};

use brida_agentes::tareas::PorAbrir;
use brida_nucleo::{RutasBrida, util};

use crate::herramientas::Preparacion;
use crate::{recados, textos};

/// Lo que ocupa en la ficha del modelo la dirección que aún no se sabe: el puerto del paso se elige al abrir.
pub const DIRECCION: &str = "@BRIDA_MODELO@";
/// Lo más que se lee de las instrucciones de la persona.
const TOPE_INSTRUCCIONES: usize = 256 * 1024;

/// Corre dentro del recinto: ahí ya se sabe por qué puerto se habla con el modelo.
const GUION: &str = r#"#!/bin/sh
# Brida: deja a OMP con el modelo de esta tarea y nada más.
suyo=${0%/*}
agente=$HOME/.omp/agent
mkdir -p "$agente" || exit
# Copia lo que le llega con «$2» donde ponga «$1». Lo hace la propia consola: esa dirección lleva la clave de la tarea, y en los
# argumentos de otro programa la vería cualquiera.
poner() {
    while IFS= read -r linea || [ -n "$linea" ]; do
        case $linea in *"$1"*) linea=${linea%%"$1"*}$2${linea#*"$1"} ;; esac
        printf '%s\n' "$linea"
    done
}
antes=$(umask)
umask 077
poner @BRIDA_MODELO@ "$BRIDA_MODELO" < "$suyo/models.yml" > "$agente/models.yml" || exit
cat "$suyo/config.yml" > "$agente/config.yml" || exit
cat "$suyo/AGENTS.md" > "$agente/AGENTS.md" || exit
poner @BRIDA@ "${BRIDA_MODELO%/v1}" < "$suyo/mcp.json" > "$agente/mcp.json" || exit
umask "$antes"
# Sin esperar a sus herramientas, en un Mac ocupado el primer turno sale sin ellas y no puede decir que ha acabado.
export OMP_MCP_STARTUP_TIMEOUT_MS=0
# Con la versión puesta no la busca en internet; solo sirve para una cuenta que aquí no hay.
export PI_AI_CODEX_CLIENT_VERSION=1.0.0
# Al leer un lenguaje poco común descargaría su gramática de GitHub, y la tarea se quedaría esperando a la persona. Aquí no hay
# ninguna: sin ella, OMP enseña el archivo tal cual.
export PI_GRAMMARS_URL="${BRIDA_MODELO%/v1}/brida/gramaticas"
exec "$@"
"#;

/// Sin asistente inicial, sin buscar versiones nuevas (de eso se ocupa Brida) y sin preguntar por su cuenta a proveedores que no se
/// usan: cada salida así le preguntaría a la persona por un sitio que la tarea no ha pedido. Los servidores de herramientas, solo
/// para esta sesión: el común los dejaría abiertos al acabar. Tampoco adivina lo siguiente que escribirá la persona, que cuesta otra
/// petición del modelo en cada turno. Lo que quiera preguntar va por Brida, que lo enseña aunque nadie mire el terminal; y las
/// herramientas de Brida, a la vista: OMP las escondería detrás de la consola, y un modelo pequeño no las encuentra ahí. Un agente no
/// lanza otros: la cola cuenta una conversación por tarea, y lo que dijera uno de ellos parecería de la tarea. Su barra no lleva la
/// petición de cambios de la rama, que la pregunta a GitHub con `gh` cada poco, y no manda informes de sus herramientas a sus autores.
const AJUSTES: &str = "\
startup:
  setupWizard: false
  checkUpdate: false
marketplace:
  autoUpdate: off
composer:
  predictions: false
  bar: [mode, path, git, cost]
statusLine:
  preset: custom
  leftSegments: [pi, vim, model, mode, path, git, context_pct, cost]
  rightSegments: [session_name]
dev:
  autoqa: false
mcp:
  shared: false
  enableProjectConfig: false
ask:
  enabled: false
task:
  maxRecursionDepth: 0
tools:
  commands: false
";

/// Lo que Brida atiende en el puerto de la tarea ([`crate::canal`]).
const HERRAMIENTAS: &str = r#"{"mcpServers": {"brida": {"type": "http", "url": "@BRIDA@/brida/mcp"}}}
"#;

/// Los proveedores que trae OMP 19.8. Al arrancar pregunta a muchos qué modelos tienen, aunque no haya cuenta.
const PROVEEDORES: &str = "\
abliteration aiand aimlapi alibaba-coding-plan alibaba-token-plan amazon-bedrock anthropic antigravity-cli apple \
arkanecloud azure baseten bedrock-mantle bifrost cerebras charm-hyper chutes cline-pass cloudflare-ai-gateway \
cloudflare-workers-ai commandcode coralbricks coralbricks-subscription coreweave cursor deepinfra deepseek devin \
firepass fireworks fireworks-nexus github-copilot gitlab-duo gitlab-duo-agent gmi-cloud google google-ai-ultra \
google-vertex groq helmcode huggingface inception kilo kimi-code kimi-code-global kiro liquid litellm llama.cpp \
lm-studio local meta minimax minimax-cn minimax-code minimax-code-cn mistral modal modular moonshot muse-code nace \
nanogpt neuralwatt novita nvidia ollama ollama-cloud openai openai-codex opencode-go opencode-zen openrouter otari \
qianfan qwen-portal refuseless sakana sambanova sarvam scaleway siliconflow siliconflow-cn singularityapi-dev \
singularityapi-tech snowflake stencil stepfun subq synthetic together typesafe umans venice vercel-ai-gateway verda \
vllm wafer-serverless web xai xai-oauth xiaomi xiaomi-token-plan-ams xiaomi-token-plan-cn xiaomi-token-plan-sgp \
yolo-auto zai zenmux zhipu-coding-plan";

/// Lo mismo de la versión que se abre, que puede traer más. Va en el paquete de al lado; si no está, valen los de arriba.
fn proveedores(programa: &Path) -> BTreeSet<String> {
    let suyos = programa
        .canonicalize()
        .ok()
        .and_then(|real| {
            let paquetes = real.parent()?.parent()?.parent()?;
            util::leer_json(&paquetes.join("pi-catalog/src/compat/rules.json"))
        })
        .and_then(|reglas| Some(reglas.get("providers")?.as_object()?.clone()))
        .unwrap_or_default();
    PROVEEDORES
        .split(' ')
        .map(str::to_owned)
        .chain(suyos.into_iter().map(|(id, _)| id))
        .filter(|id| {
            id.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-.".contains(&b))
        })
        .collect()
}

/// El OMP de este Mac. Un guion de la consola que lo envuelve no vale: encerrado no encontraría lo que prepara.
pub(crate) fn localizar(rutas: &RutasBrida) -> Option<PathBuf> {
    let casa = Path::new(rutas.home());
    let suyos = [
        casa.join(".bun/bin/omp"),
        casa.join("Library/Application Support/Tern/omp/bin/omp"),
        casa.join(".local/bin/omp"),
    ];
    let de_todos = ["/opt/homebrew/bin/omp", "/usr/local/bin/omp"].map(PathBuf::from);
    let de_todos = de_todos.into_iter().filter(|_| !rutas.aislado());
    suyos
        .into_iter()
        .chain(de_todos)
        .find(|ruta| ejecutable(ruta) && !es_guion_de_consola(ruta))
}

fn ejecutable(ruta: &Path) -> bool {
    ruta.metadata()
        .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

fn es_guion_de_consola(ruta: &Path) -> bool {
    let mut inicio = Vec::new();
    let leido = File::open(ruta).and_then(|f| f.take(128).read_to_end(&mut inicio));
    let primera = inicio.split(|b| *b == b'\n').next().unwrap_or_default();
    let primera = String::from_utf8_lossy(primera);
    leido.is_err() || (primera.starts_with("#!") && primera.trim_end().ends_with("sh"))
}

/// Lo que hay que dejarle hecho. `ficha` es su `models.yml`, con [`DIRECCION`] donde va la del modelo. Con
/// `de_la_persona`, su carpeta, lleva también las instrucciones que tenga escritas para OMP.
pub(crate) fn preparacion(
    programa: &Path,
    ficha: String,
    de_la_persona: Option<&Path>,
    idioma: &str,
) -> Preparacion {
    let mut instrucciones = textos::INSTRUCCIONES.en(idioma, &[]);
    if let Some(persona) = de_la_persona
        && let Ok(suyas) = std::fs::read_to_string(persona.join(".omp/agent/AGENTS.md"))
        && suyas.len() <= TOPE_INSTRUCCIONES
    {
        instrucciones.push_str("\n\n");
        instrucciones.push_str(&suyas);
    }
    let apagados: Vec<String> = proveedores(programa).into_iter().collect();
    let ajustes = format!("{AJUSTES}disabledProviders: [{}]\n", apagados.join(", "));
    Preparacion {
        guion: GUION,
        archivos: vec![
            ("models.yml", ficha),
            ("config.yml", ajustes),
            ("AGENTS.md", instrucciones),
            ("mcp.json", HERRAMIENTAS.to_owned()),
        ],
    }
}

/// Los argumentos de OMP. La sesión lleva el identificador de la tarea: con el mismo sigue la conversación donde estaba. Dentro de
/// la copia no pregunta por cada archivo, porque no puede estropear nada de fuera.
pub(crate) fn argumentos(
    tarea: &str,
    copia: &Path,
    pedido: &PorAbrir,
    permitidos: &[String],
    idioma: &str,
) -> Vec<String> {
    let encargo = recados::al_abrir(pedido, permitidos, idioma);
    vec![
        format!("--model=local-mcode/{}", pedido.modelo),
        format!("--session-id={tarea}"),
        "--approval-mode=yolo".to_owned(),
        // Un repositorio puede traer sus propios servidores de herramientas, y hasta uno que se haga pasar por el de Brida. Tampoco
        // sus ajustes mandan sobre estos.
        con_los_ajustes(copia),
        "--only-mcp=brida".to_owned(),
        // Tras `--` nada es una opción, y con un espacio delante «@algo» no se toma por un archivo.
        "--".to_owned(),
        if encargo.starts_with('@') {
            format!(" {encargo}")
        } else {
            encargo
        },
    ]
}

/// Dónde ve la tarea que vive en `copia` un archivo que se le deja preparado.
pub(crate) fn preparado(copia: &Path, nombre: &str) -> PathBuf {
    copia.join("herramientas/preparacion").join(nombre)
}

/// Los ajustes de Brida por encima de los del repositorio: en la casa de la tarea, mandarían los de él.
fn con_los_ajustes(copia: &Path) -> String {
    format!("--config={}", preparado(copia, "config.yml").display())
}

/// OMP sin pantalla, para leer unos cambios y contestar con la forma que se le deje. Solo tiene herramientas que leen, y no
/// mira las instrucciones del repositorio: las ha podido escribir quien hizo la tarea.
pub(crate) fn argumentos_para_leer(modelo: &str, copia: &Path, encargo: &str) -> Vec<String> {
    let esquema = preparado(copia, crate::repaso::ESQUEMA);
    [
        "-p",
        "--no-session",
        "--no-title",
        "--no-tools",
        "--tools=read,grep,glob",
        "--no-context-files",
        "--no-rules",
        "--no-skills",
        "--no-extensions",
        "--no-lsp",
        "--approval-mode=yolo",
        &con_los_ajustes(copia),
        &format!("--output-schema={}", esquema.display()),
        &format!("--model=local-mcode/{modelo}"),
        "--",
        encargo,
    ]
    .map(str::to_owned)
    .to_vec()
}

/// Lo que se le deja hecho a quien lee: lo de siempre, los cambios y la forma de la respuesta.
pub(crate) fn preparacion_para_leer(
    programa: &Path,
    ficha: String,
    (cambios, esquema): (String, String),
    idioma: &str,
) -> Preparacion {
    let mut hecha = preparacion(programa, ficha, None, idioma);
    hecha.archivos.push((crate::repaso::ESQUEMA, esquema));
    hecha.archivos.push((crate::repaso::CAMBIOS, cambios));
    hecha
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Uno que se quede encendido pregunta al arrancar por un sitio de internet, y la tarea espera a la persona.
    #[test]
    fn no_queda_encendido_ningun_proveedor_por_como_esta_escrito() {
        let todos = proveedores(Path::new("/no/esta"));
        for id in ["google-vertex", "llama.cpp", "zhipu-coding-plan"] {
            assert!(todos.contains(id), "{id}");
        }
        let sin_partir = |id: &String| !id.is_empty() && !id.starts_with('-') && !id.ends_with('-');
        assert!(todos.iter().all(sin_partir), "{todos:?}");
        assert!(!todos.contains("vertex"));
    }

    /// Cada una de estas cosas sale a internet sin que la tarea lo haya pedido.
    #[test]
    fn omp_no_sale_a_internet_por_su_cuenta() {
        let apagado = [
            "  checkUpdate: false",
            "  autoUpdate: off",
            "  shared: false",
            "  autoqa: false",
        ];
        for ajuste in apagado {
            assert!(AJUSTES.lines().any(|l| l == ajuste), "{ajuste}");
        }
        let barras: Vec<&str> = AJUSTES
            .lines()
            .filter(|l| l.contains("Segments:") || l.contains(" bar:"))
            .collect();
        assert_eq!(barras.len(), 3, "{barras:?}");
        for barra in barras {
            let partes: Vec<&str> = barra.split(['[', ']', ',', ' ']).collect();
            assert!(
                !partes.contains(&"pr") && !partes.contains(&"usage"),
                "{barra}"
            );
        }
        assert!(GUION.contains("export PI_GRAMMARS_URL=\"${BRIDA_MODELO%/v1}/"));
    }
}
