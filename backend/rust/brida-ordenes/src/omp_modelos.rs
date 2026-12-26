//! `omp-modelos`: genera `~/.omp/agent/models.yml` a partir del catálogo de modelos locales y
//! mantiene el modelo por defecto y la compactación de `~/.omp/agent/config.yml` (antes el Python
//! `backend/bin/omp-modelos`).
//!
//! El ejecutable entero se resuelve aquí; los estados que `serde_json` no lee igual que
//! `json.load` y los archivos que el original deja con traza se declinan al original, que responde
//! con su propio error.

use std::ffi::OsString;
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::Duration;

use brida_nucleo::argumentos::{Revision, revisar};
use brida_nucleo::json_py;
use brida_nucleo::modelo_omision::{self, Uso};
use brida_nucleo::{Entorno, RutasBrida};
use serde_json::{Map, Value, json};

use crate::FilaDerivable;
use crate::harness::{FalloHijo, corre};
use crate::harness_config::{Lectura, entero, lee_json, reserva, ventana_harness};
use crate::py;

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[("omp-modelos", None, ejecutar)];

/// Opciones con efecto (el conjunto que el `main` original pasa a `revisar`).
const CONOCIDAS: &[&str] = &["--ver"];

/// El docstring del original: `--help` lo imprime byte a byte (y `print` añade su salto).
const AYUDA: &str = "Genera ~/.omp/agent/models.yml a partir del catálogo de modelos locales.\n\nLa fuente de verdad es la misma que usa MiniMax Code: `~/.minimax/modelos-locales.json`\n(lo escribe `mcode-catalogo` escaneando ~/AI/models). Así un modelo que descargues\naparece en los dos harnesses sin tocar nada, con la MISMA ventana de contexto —\nque es la que de verdad sirve el gestor, no la teórica del modelo: si omp creyera\ntener 262.144 con un Bonsai servido a 65.536, no compactaría a tiempo.\n\nTodos los modelos locales van por el gestor PROPIO de omp (`mcode-servidor --instancia\nomp`, 127.0.0.1:8792; cada harness tiene el suyo), que los arranca bajo demanda, los\ndescarga al cerrar y nunca deja dos cargados a la vez en el Mac. El proveedor sigue\nllamándose `local-mcode` para no romper el modelo por defecto ni las sesiones guardadas.\n\nDeepSeek NO se declara: es un proveedor integrado de omp que toma\nDEEPSEEK_API_KEY del entorno.\n\nEn un OMP que la persona ya usaba solo se añade ese proveedor a los suyos: ni sus otros\nproveedores ni sus ajustes cambian.\n\nUso:  omp-modelos [--ver]\n";

/// Así empieza el `models.yml` que genera Brida. Sin esta línea, el archivo es de la persona.
const FIRMA: &str = "# Proveedores de modelos de omp — GENERADO por ";

/// La deja Brida en la carpeta de un OMP que estrena ella (`MARCA_ESTRENO_OMP` de `puertos_gestores.py`).
const MARCA_ESTRENO: &str = "brida-estreno";

/// Lo que se devuelve si los modelos de la persona están escritos de una forma que Brida no sabe ampliar
/// (`MODELOS_A_MANO` de `puertos_gestores.py`).
const MODELOS_A_MANO: u8 = 3;

/// Cómo omp mantiene el contexto con los modelos locales (comprobado en omp 18.3.0 y llama.cpp).
const METODOS_COMPACTACION: &[&str] = &["remote", "handoff", "shake", "soft"];

/// La compactación que el original usa cuando el catálogo no trae la suya.
const COMPACTAR_DEFECTO: i64 = 98304;

/// Los nombres de siempre para los modelos que el catálogo no nombra.
const NOMBRES: &[(&str, &str)] = &[
    ("bonsai2-27b", "Bonsai 2 27B (local, 131k, visión)"),
    (
        "qwen3.6-35b-a3b-uncensored",
        "Qwen3.6 35B A3B sin censura (local, visión)",
    ),
    ("ornith-1.5-9b", "Ornith 1.5 9B (local, visión)"),
    ("lfm2.5-8b-a1b", "LFM2.5 8B A1B (local)"),
    ("mimo-v2.6-9b", "MiMo V2.6 9B (local, visión)"),
    (
        "sensenova-loop-9b",
        "SenseNova Loop 9B 8 bits (local, 512K, solo texto)",
    ),
    (
        "inkling-2-mini",
        "Inkling 2 Mini (local, visión, contexto largo)",
    ),
    ("qwen4-35b-a3b", "Qwen4 35B A3B (local, visión, 256K)"),
    (
        "qwen4-35b-a3b-uncensored",
        "Qwen4 35B A3B sin censura (local, visión, 256K)",
    ),
    (
        "qwen3.8-flash-next",
        "Qwen3.8 Flash Next (local, visión, contexto largo)",
    ),
    ("hy4-flash", "Hy4 Flash 220B (local, visión)"),
];

/// `DeepSeek` retiró estos modelos; omp los sigue listando, así que se rebautizan en el selector.
const RETIRADOS_DEEPSEEK: &[(&str, &str)] = &[
    (
        "deepseek-v4-flash",
        "DeepSeek V4 Flash — RETIRADO (usa deepseek-flash)",
    ),
    (
        "deepseek-v4-flash-vision-exp",
        "DeepSeek V4 Flash Vision — RETIRADO (usa deepseek-flash)",
    ),
];

/// Los esfuerzos de razonamiento que admite cada modelo cuando no son los estándar. El Bonsai 2
/// hereda la plantilla de Qwen3.8 de `PrismML`: solo medium y xhigh, y arranca en el de fábrica.
fn esfuerzos_de(ident: &str) -> Option<(&'static [&'static str], &'static str)> {
    match ident {
        "bonsai2-27b" => Some((&["medium", "xhigh"], "xhigh")),
        _ => None,
    }
}

/// El dialecto de razonamiento de cada modelo (el orden de las claves es el de la salida).
fn compat_de(ident: &str) -> Option<Vec<(&'static str, Value)>> {
    Some(match ident {
        "bonsai2-27b" => vec![
            (
                "thinkingFormat",
                Value::String("qwen-chat-template".to_owned()),
            ),
            ("qwenTemplateReasoningEffort", Value::Bool(true)),
        ],
        "mimo-v2.6-9b" | "lfm3-1.7b" | "lfm3-vl-2b" | "sensenova-loop-9b" | "ornith-1.5-9b"
        | "qwen3.8-flash-next" => vec![(
            "thinkingFormat",
            Value::String("qwen-chat-template".to_owned()),
        )],
        _ => return None,
    })
}

/// Un valor de compatibilidad como lo escribe el YAML: los booleanos en minúscula.
fn valor_compat(valor: &Value) -> String {
    match valor {
        Value::Bool(booleano) => if *booleano { "true" } else { "false" }.to_owned(),
        otro => py::texto_de(Some(otro)),
    }
}

/// Las líneas YAML de un modelo (antes `yaml_modelo`).
fn yaml_modelo(ident: &str, spec: &Map<String, Value>) -> Vec<String> {
    let nombre = match spec.get("nombre") {
        Some(nombre) if brida_nucleo::json_py::verdadero(Some(nombre)) => {
            py::texto_de(Some(nombre))
        }
        _ => NOMBRES
            .iter()
            .find(|(clave, _)| *clave == ident)
            .map_or_else(
                || format!("{ident} (local)"),
                |(_, valor)| (*valor).to_owned(),
            ),
    };
    let mut lineas = vec![
        format!("      - id: {ident}"),
        format!("        name: {nombre}"),
        "        reasoning: true".to_owned(),
    ];
    if let Some((esfuerzos, nivel)) = esfuerzos_de(ident) {
        lineas.extend([
            "        thinking:".to_owned(),
            "          mode: effort".to_owned(),
            format!("          efforts: [{}]", esfuerzos.join(", ")),
            format!("          defaultLevel: {nivel}"),
        ]);
    }
    if let Some(compat) = compat_de(ident) {
        lineas.push("        compat:".to_owned());
        for (clave, valor) in compat {
            lineas.push(format!("          {clave}: {}", valor_compat(&valor)));
        }
    }
    let entrada = if brida_nucleo::json_py::verdadero(spec.get("vision")) {
        "text, image"
    } else {
        "text"
    };
    let ventana = ventana_harness(spec);
    lineas.extend([
        format!("        input: [{entrada}]"),
        format!("        contextWindow: {ventana}"),
        format!("        maxTokens: {ventana}"),
        "        cost: {input: 0, output: 0, cacheRead: 0, cacheWrite: 0}".to_owned(),
    ]);
    lineas
}

/// Dónde atiende el gestor de OMP en este Mac.
fn direccion_del_gestor(puerto: u16) -> String {
    format!("http://127.0.0.1:{puerto}/v1")
}

/// El proveedor de Brida, con los modelos del catálogo.
fn bloque_de_brida(catalogo: &Map<String, Value>, direccion: &str) -> Vec<String> {
    let mut bloque = vec![
        "  local-mcode:".to_owned(),
        format!("    baseUrl: {direccion}"),
        "    api: openai-completions".to_owned(),
        "    auth: none".to_owned(),
        "    models:".to_owned(),
    ];
    let mut ids: Vec<&String> = catalogo.keys().collect();
    ids.sort();
    for ident in ids {
        // La precomprobación ya garantiza que cada entrada es un objeto.
        let Some(spec) = catalogo.get(ident).and_then(Value::as_object) else {
            continue;
        };
        if brida_nucleo::json_py::verdadero(spec.get("ambiguo")) {
            continue;
        }
        bloque.extend(yaml_modelo(ident, spec));
    }
    bloque
}

/// El `models.yml` de un OMP que solo conoce `modelo`, en `direccion`: el de una tarea en su copia. `None` si el modelo no está en
/// el catálogo.
#[must_use]
pub fn ficha(rutas: &RutasBrida, modelo: &str, direccion: &str) -> Option<String> {
    let ruta = crate::harness_config::ruta_catalogo(rutas.home());
    let Catalogo::Listo(catalogo) = leer_catalogo(&ruta)? else {
        return None;
    };
    let spec = catalogo.get(modelo)?.as_object()?;
    let solo = Map::from_iter([(modelo.to_owned(), Value::Object(spec.clone()))]);
    let mut lineas = vec!["providers:".to_owned()];
    lineas.extend(bloque_de_brida(&solo, direccion));
    // El gestor pasa el `reasoning_effort` normal a la plantilla de cada modelo, también para apagarlo. Si no se dice, OMP lo
    // averigua con diez peticiones, y otra vez en cada casa nueva.
    if spec
        .get("razonamiento_plantilla")
        .is_some_and(Value::is_object)
    {
        lineas.push(
            "        compat: {thinkingFormat: openai, reasoningDisableMode: none-effort}"
                .to_owned(),
        );
    }
    lineas.push(String::new());
    Some(lineas.join("\n"))
}

/// El que lee omp: `models.yml` y, si no está, `models.yaml`.
fn archivo_de_modelos(agente: &str) -> String {
    let habitual = format!("{agente}/models.yml");
    let otro = format!("{agente}/models.yaml");
    if Path::new(&otro).exists() && !Path::new(&habitual).exists() {
        otro
    } else {
        habitual
    }
}

/// ¿Este OMP ya lo usaba la persona? Lo dice su archivo de modelos y, si aún no hay, que tenga algo sin haberlo
/// estrenado Brida: el suyo también se puede abrir antes de tener ningún modelo.
fn de_la_persona(agente: &str, modelos: &str) -> bool {
    if let Ok(texto) = crate::lectura::lee(Path::new(modelos)) {
        return !texto.starts_with(FIRMA);
    }
    let agente = Path::new(agente);
    !agente.join(MARCA_ESTRENO).exists()
        && ["agent.db", "models.json", "config.yml"]
            .iter()
            .any(|nombre| agente.join(nombre).exists())
}

/// El resto de `linea` tras la clave con la que empieza, con comillas o sin ellas, y sus dos puntos.
fn clave(linea: &str) -> Option<(&str, &str)> {
    let sin_abrir = linea.strip_prefix(['"', '\'']).unwrap_or(linea);
    let largo = sin_abrir
        .find(|c: char| !(c.is_alphanumeric() || matches!(c, '_' | '.' | '-')))
        .unwrap_or(sin_abrir.len());
    let (nombre, resto) = sin_abrir.split_at(largo);
    let resto = resto.strip_prefix(['"', '\'']).unwrap_or(resto);
    (!nombre.is_empty()).then_some((nombre, resto))
}

/// El archivo de la persona con el proveedor de Brida añadido o al día, y lo demás igual. `None` si está escrito de una
/// forma en la que no se puede añadir una línea sin arriesgarse a romperlo.
fn con_los_de_brida(texto: &str, bloque: &[String]) -> Option<String> {
    let lineas = py::lineas(texto);
    let con_contenido = |i: usize| !lineas[i].trim().is_empty();
    let mut raiz: Vec<usize> = (0..lineas.len())
        .filter(|&i| con_contenido(i) && !lineas[i].starts_with([' ', '#']))
        .collect();
    if raiz.first().is_some_and(|&i| lineas[i].trim_end() == "---") {
        raiz.remove(0);
    }
    let mut suyas = Vec::new();
    for &i in &raiz {
        let (nombre, resto) = clave(lineas[i])?;
        let valor = resto.strip_prefix(':')?;
        if !valor.is_empty() && !valor.starts_with(char::is_whitespace) {
            return None;
        }
        if nombre == "providers" {
            suyas.push((i, valor.trim_start()));
        }
    }
    let juntar = |antes: &[&str], nuevas: &[String], despues: &[&str]| {
        let todas: Vec<&str> = antes
            .iter()
            .copied()
            .chain(nuevas.iter().map(String::as_str))
            .chain(despues.iter().copied())
            .collect();
        format!("{}\n", todas.join("\n"))
    };
    let (ini, valor) = match suyas[..] {
        [] => {
            let mut nuevas = vec!["providers:".to_owned()];
            nuevas.extend_from_slice(bloque);
            return Some(juntar(&lineas, &nuevas, &[]));
        }
        [unica] => unica,
        _ => return None,
    };
    if !valor.is_empty() && !valor.starts_with('#') {
        return None;
    }
    let fin = raiz
        .iter()
        .copied()
        .find(|&i| i > ini)
        .unwrap_or(lineas.len());
    let dentro: Vec<usize> = (ini + 1..fin)
        .filter(|&i| con_contenido(i) && !lineas[i].trim_start().starts_with('#'))
        .collect();
    let margen = dentro.first().map_or("  ", |&i| {
        &lineas[i][..lineas[i].len() - lineas[i].trim_start().len()]
    });
    if margen.chars().any(|c| c != ' ') {
        return None;
    }
    let nuevas: Vec<String> = bloque
        .iter()
        .map(|linea| format!("{margen}{}", &linea[2..]))
        .collect();
    let previo = dentro.iter().copied().find(|&i| {
        lineas[i]
            .strip_prefix(margen)
            .and_then(clave)
            .is_some_and(|(nombre, resto)| {
                nombre == "local-mcode" && resto.trim_start().starts_with(':')
            })
    });
    let Some(previo) = previo else {
        return Some(juntar(&lineas[..=ini], &nuevas, &lineas[ini + 1..]));
    };
    // Acaba en su última línea con contenido: lo que haya entre dos proveedores es de quien lo escribió.
    let ultima = (previo + 1..fin)
        .filter(|&i| con_contenido(i))
        .take_while(|&i| lineas[i].len() - lineas[i].trim_start_matches(' ').len() > margen.len())
        .last()
        .unwrap_or(previo);
    Some(juntar(&lineas[..previo], &nuevas, &lineas[ultima + 1..]))
}

/// Lo que queda en el archivo de la persona, o `None` si no se puede tocar. `models.json` es de un omp antiguo, que lo
/// convierte al abrirse si no encuentra otro.
fn junto_a_los_suyos(agente: &str, actual: &str, bloque: &[String]) -> Option<String> {
    let antiguo = actual.is_empty() && Path::new(agente).join("models.json").exists();
    (!antiguo)
        .then(|| con_los_de_brida(actual, bloque))
        .flatten()
}

/// Lee el catálogo; `None` si hay que declinar porque el original lo lee de otra forma.
fn leer_catalogo(ruta: &str) -> Option<Catalogo> {
    match lee_json(Path::new(ruta)) {
        Lectura::Ausente => Some(Catalogo::Falta(std::io::Error::from_raw_os_error(2))),
        Lectura::Error(error) => Some(Catalogo::Falta(error)),
        Lectura::Declina => None,
        // Un catálogo que no es objeto revienta en el original (`.values()`).
        Lectura::Datos(valor) => valor
            .as_object()
            .filter(|catalogo| crate::harness_config::entradas_fieles(catalogo))
            .map(|catalogo| Catalogo::Listo(catalogo.clone())),
    }
}

/// El texto de `models.yml` (antes `generar`), a partir del catálogo ya leído.
///
/// # Errors
///
/// Si `models-extra.yml` no se puede leer; la precomprobación lo descarta antes.
fn generar(catalogo: &Map<String, Value>, extra: &str, puerto: u16) -> Result<String, String> {
    let mut partes = vec![
        format!("{FIRMA}omp-modelos a partir de"),
        "# ~/.minimax/modelos-locales.json (el catálogo compartido con MiniMax Code).".to_owned(),
        "# No editar a mano: se regenera en cada arranque de omp.".to_owned(),
        "#".to_owned(),
        format!(
            "# Los modelos locales van por el gestor propio de omp (127.0.0.1:{puerto}): los arranca bajo"
        ),
        "# demanda, sirve uno a la vez y los descarga al cerrar omp. DeepSeek es un".to_owned(),
        "# proveedor integrado (DEEPSEEK_API_KEY): aquí solo se marcan sus nombres retirados."
            .to_owned(),
        String::new(),
        "providers:".to_owned(),
    ];
    partes.extend(bloque_de_brida(catalogo, &direccion_del_gestor(puerto)));
    partes.extend([
        String::new(),
        "  deepseek:".to_owned(),
        "    modelOverrides:".to_owned(),
    ]);
    for (ident, nombre) in RETIRADOS_DEEPSEEK {
        partes.extend([
            format!("      {ident}:"),
            format!("        name: \"{nombre}\""),
        ]);
    }
    let ruta_extra = Path::new(extra);
    if ruta_extra.is_file() {
        let texto = crate::lectura::lee(ruta_extra).map_err(|fallo| fallo.to_string())?;
        let propias: Vec<String> = py::lineas(&texto)
            .iter()
            .filter(|linea| {
                let sin_comentario =
                    !linea.trim().is_empty() && !linea.trim_start().starts_with('#');
                sin_comentario || linea.starts_with("  ")
            })
            .map(|linea| (*linea).to_owned())
            .collect();
        if !propias.is_empty() {
            partes.push(String::new());
            partes.push("  # ── Proveedores propios (models-extra.yml) ──".to_owned());
            partes.extend(propias);
        }
    }
    Ok(format!("{}\n", partes.join("\n")))
}

/// Pone el modelo por omisión en `config.yml` si falta o apunta a un modelo local retirado. Sin
/// modelos instalados no se escribe nada.
///
/// # Errors
///
/// El texto del fallo de lectura o escritura, como el `{e}` del aviso del original.
fn asegurar_por_defecto(catalogo: &Map<String, Value>, config: &str) -> Result<(), String> {
    let Some(elegido) = modelo_omision::elegir(modelo_omision::fichas(catalogo), Uso::Chat) else {
        return Ok(());
    };
    let por_defecto = format!("local-mcode/{elegido}");
    // FileNotFoundError: el original sale sin tocar nada.
    let Ok(texto) = crate::lectura::lee(Path::new(config)) else {
        return Ok(());
    };
    let mut lineas: Vec<String> = py::lineas(&texto)
        .iter()
        .map(|linea| (*linea).to_owned())
        .collect();
    if !papeles_en_bloque(&lineas) {
        return Ok(());
    }
    let ini = if let Some(indice) = lineas.iter().position(|linea| linea == "modelRoles:") {
        indice
    } else {
        lineas.insert(0, "modelRoles:".to_owned());
        0
    };
    let mut fin = ini + 1;
    while fin < lineas.len() && (lineas[fin].starts_with("  ") || lineas[fin].trim().is_empty()) {
        fin += 1;
    }
    if let Some(indice) = (ini + 1..fin).find(|&k| lineas[k].starts_with("  default:")) {
        let valor = lineas[indice]
            .split_once(':')
            .map_or("", |(_, resto)| resto)
            .trim()
            .trim_matches(['"', '\'']);
        if !valor.starts_with("local-mcode/") {
            return Ok(());
        }
        let resto = valor.split_once('/').map_or("", |(_, resto)| resto);
        let ident = resto.split_once(':').map_or(resto, |(antes, _)| antes);
        if catalogo.contains_key(ident) {
            return Ok(());
        }
        lineas[indice] = format!("  default: {por_defecto}");
    } else {
        lineas.insert(ini + 1, format!("  default: {por_defecto}"));
    }
    escribir_config(config, &lineas)?;
    let _ = writeln!(
        std::io::stderr(),
        "omp-modelos: modelo por defecto repuesto → {por_defecto}"
    );
    Ok(())
}

/// Si `modelRoles` no está o tiene la forma con la que lo escribe omp. Con otra (entre llaves, con comillas o con otra
/// sangría), añadir una línea repetiría la clave o rompería el archivo.
fn papeles_en_bloque(lineas: &[String]) -> bool {
    let suyas: Vec<usize> = (0..lineas.len())
        .filter(|&i| {
            lineas[i]
                .trim_start_matches(['"', '\''])
                .strip_prefix("modelRoles")
                .is_some_and(|resto| {
                    resto
                        .strip_prefix(['"', '\''])
                        .unwrap_or(resto)
                        .trim_start()
                        .starts_with(':')
                })
        })
        .collect();
    let [papeles] = suyas[..] else {
        return suyas.is_empty();
    };
    let mut hijas = lineas[papeles + 1..]
        .iter()
        .take_while(|linea| linea.trim().is_empty() || linea.starts_with(' '))
        .filter(|linea| !linea.trim().is_empty() && !linea.trim_start().starts_with('#'))
        .peekable();
    let sangria = hijas.peek().is_none_or(|primera| {
        primera
            .strip_prefix("  ")
            .is_some_and(|resto| !resto.starts_with(char::is_whitespace))
    });
    lineas[papeles] == "modelRoles:"
        && sangria
        && !hijas.any(|l| l.starts_with("  \"default\"") || l.starts_with("  'default'"))
}

/// El buscador de omp que no pide clave.
const BUSCADOR: &str = "web/exa";
/// `web/public` reparte la consulta entre varios buscadores, y `duckduckgo` es uno.
const BUSCADORES_RETIRADOS: &[&str] = &["web/duckduckgo", "web/public"];

/// Los modelos de un papel o de un relevo: omp los admite en lista o en un texto separado por comas.
fn trozos(valor: Option<&Value>) -> Vec<String> {
    let partes: Vec<&str> = match valor {
        Some(Value::String(texto)) => texto.split(',').collect(),
        Some(Value::Array(lista)) => lista.iter().filter_map(Value::as_str).collect(),
        _ => Vec::new(),
    };
    partes
        .into_iter()
        .map(str::trim)
        .filter(|parte| !parte.is_empty())
        .map(str::to_owned)
        .collect()
}

/// Un buscador sin su nivel de razonamiento (`web/exa:low`).
fn sin_nivel(buscador: &str) -> &str {
    buscador.split(':').next().unwrap_or(buscador)
}

fn retirado(buscador: &str) -> bool {
    BUSCADORES_RETIRADOS.contains(&sin_nivel(buscador))
}

/// `modelRoles` y `retry.fallbackChains` de omp sin `duckduckgo`, tampoco de relevo; el orden de lo demás no cambia.
///
/// Sin otro buscador elegido se usa Exa, que no pide clave, y sola: si no hay lista de relevo, omp pone la suya, que lleva
/// `duckduckgo`. `web/public` se queda solo si es lo primero que eligió la persona.
fn con_buscador(
    papeles: &Map<String, Value>,
    relevos: &Map<String, Value>,
) -> (Map<String, Value>, Map<String, Value>) {
    let elegidos = trozos(papeles.get("web"));
    let mut web: Vec<String> = elegidos
        .iter()
        .enumerate()
        .filter(|(i, b)| !retirado(b) || (*i == 0 && b.starts_with("web/public")))
        .map(|(_, b)| b.clone())
        .collect();
    if web.is_empty() {
        web.push(BUSCADOR.to_owned());
    }
    let mut papeles = papeles.clone();
    if web != elegidos {
        papeles.insert("web".to_owned(), json!(web.join(",")));
    }
    let limpia = |lista: &Value| -> Vec<String> {
        trozos(Some(lista))
            .into_iter()
            .filter(|b| !retirado(b))
            .collect()
    };
    let mut nuevos = Map::new();
    for (clave, lista) in relevos {
        let quedan = limpia(lista);
        let valor = if quedan == trozos(Some(lista)) {
            lista.clone()
        } else {
            json!(quedan)
        };
        nuevos.insert(clave.clone(), valor);
    }
    let previos = relevos.get("web");
    let de_web = previos.map_or_else(Vec::new, limpia);
    if !previos.is_some_and(Value::is_array) || de_web != trozos(previos) {
        // omp solo atiende a una lista. Quien eligió otro buscador y se queda sin relevo tiene Exa.
        let relevo = if de_web.is_empty() && sin_nivel(&web[0]) != BUSCADOR {
            vec![BUSCADOR.to_owned()]
        } else {
            de_web
        };
        nuevos.insert("web".to_owned(), json!(relevo));
    }
    (papeles, nuevos)
}

/// Lo que contesta `omp config …`: su salida, o en `Err` por qué no ha podido. Se lanza desde `agente`, la carpeta de omp:
/// en la de un proyecto, al leer mezclaría los ajustes del proyecto, y al escribir pasarían a los de todos.
fn pide_a_omp(omp_bin: &str, agente: &Path, argumentos: &[&str]) -> Result<String, String> {
    let mut orden = Command::new(omp_bin);
    orden.arg("config").args(argumentos).current_dir(agente);
    match corre(orden, Duration::from_secs(20)) {
        Ok(fin) if fin.codigo == Some(0) => Ok(fin.stdout),
        Ok(fin) => {
            let dicho = if fin.stderr.is_empty() {
                &fin.stdout
            } else {
                &fin.stderr
            };
            Err(recorta(dicho.trim()))
        }
        Err(_) => Err("omp no responde".to_owned()),
    }
}

/// Que omp busque en internet con Exa salvo que la persona eligiera otro, y nunca con `duckduckgo`.
///
/// Lo lee y lo escribe el propio omp: entiende todas las formas de su `config.yml`, conserva los comentarios y traslada los
/// ajustes antiguos (`providers.webSearch…`). Arrancarlo tarda casi un segundo, así que solo se mira si el archivo cambió.
///
/// # Errors
///
/// El texto del fallo al apuntar la huella, como el `{e}` del aviso del original.
fn asegurar_buscador(config: &str, omp_bin: &str) -> Result<(), String> {
    if !es_ejecutable(omp_bin) {
        return Ok(());
    }
    let agente = Path::new(config).parent().unwrap_or(Path::new("/"));
    let marca = agente.join("brida-buscador.sha256");
    let huella = || {
        std::fs::read(config).map_or_else(
            |_| String::new(),
            |b| brida_nucleo::motores::paquete::sha256_hex(&b),
        )
    };
    let actual = huella();
    if !actual.is_empty() && std::fs::read_to_string(&marca).is_ok_and(|m| m.trim() == actual) {
        return Ok(());
    }
    let claves = ["modelRoles", "retry.fallbackChains"];
    let mut leidos = Vec::new();
    for clave in claves {
        let valor = pide_a_omp(omp_bin, agente, &["get", clave, "--json"])
            .ok()
            .and_then(|dicho| json_py::analizar(&dicho).ok())
            .and_then(|dicho| dicho.get("value").and_then(Value::as_object).cloned());
        let Some(valor) = valor else {
            let _ = writeln!(
                std::io::stderr(),
                "omp-modelos: omp no dice qué buscador usa; lo dejo como está"
            );
            return Ok(());
        };
        leidos.push(valor);
    }
    let (papeles, relevos) = con_buscador(&leidos[0], &leidos[1]);
    for ((clave, antes), despues) in claves.into_iter().zip(leidos).zip([papeles, relevos]) {
        if antes == despues {
            continue;
        }
        let texto = json_py::volcar(&Value::Object(despues));
        if let Err(dicho) = pide_a_omp(omp_bin, agente, &["set", clave, &texto]) {
            let _ = writeln!(
                std::io::stderr(),
                "omp-modelos: buscador web: {clave} falló: {dicho}"
            );
            return Ok(());
        }
        let _ = writeln!(
            std::io::stderr(),
            "omp-modelos: buscador web: {clave} al día"
        );
    }
    std::fs::write(&marca, format!("{}\n", huella()))
        .map_err(|e| crate::lectura::error_so(&e, &marca))
}

/// Que omp compacte los modelos locales en el punto común de los tres harness.
///
/// # Errors
///
/// El texto del fallo de lectura o escritura, como el `{e}` del aviso del original.
fn asegurar_compactacion(catalogo: &Map<String, Value>, config: &str) -> Result<(), String> {
    let reservas: Vec<i64> = catalogo
        .values()
        .filter(|valor| !brida_nucleo::json_py::verdadero(valor.get("ambiguo")))
        .filter_map(|valor| {
            // INFALIBLE: la precomprobación garantiza entradas y números fieles.
            valor.as_object().and_then(|spec| {
                let compactar = spec
                    .get("compactar_en")
                    .map_or(Some(COMPACTAR_DEFECTO), entero)
                    .unwrap_or(COMPACTAR_DEFECTO);
                reserva(spec, compactar)
            })
        })
        .collect();
    if reservas.is_empty() {
        return Ok(());
    }
    let reserva = *reservas.iter().max().unwrap_or(&COMPACTAR_DEFECTO);
    let Ok(texto) = crate::lectura::lee(Path::new(config)) else {
        return Ok(());
    };
    let mut lineas: Vec<String> = py::lineas(&texto)
        .iter()
        .map(|linea| (*linea).to_owned())
        .collect();
    if let Some(ini) = lineas.iter().position(|linea| linea == "compaction:") {
        let mut fin = ini + 1;
        while fin < lineas.len() && (lineas[fin].starts_with("  ") || lineas[fin].trim().is_empty())
        {
            fin += 1;
        }
        if let Some(indice) = (ini + 1..fin).find(|&k| lineas[k].starts_with("  reserveTokens:")) {
            let actual = lineas[indice]
                .split_once(':')
                .map_or("", |(_, resto)| resto)
                .trim();
            if actual == reserva.to_string() {
                return Ok(());
            }
            lineas[indice] = format!("  reserveTokens: {reserva}");
        } else {
            lineas.insert(ini + 1, format!("  reserveTokens: {reserva}"));
        }
    } else {
        lineas.extend([
            "compaction:".to_owned(),
            format!("  reserveTokens: {reserva}"),
        ]);
    }
    escribir_config(config, &lineas)?;
    let _ = writeln!(
        std::io::stderr(),
        "omp-modelos: compactación de los modelos locales → reserva {reserva}"
    );
    Ok(())
}

/// Fija con `omp config set` el método de compactación y el asyncEnabled, solo si el texto no
/// coincide (antes `asegurar_metodo_compactacion`).
///
/// # Errors
///
/// El texto del fallo de lanzar `omp` o de agotarse su espera, como el `{e}` del original.
fn asegurar_metodo(config: &str, omp_bin: &str) -> Result<(), String> {
    let Ok(texto) = crate::lectura::lee(Path::new(config)) else {
        return Ok(());
    };
    if !es_ejecutable(omp_bin) {
        return Ok(());
    }
    let lineas: Vec<(&str, bool)> = lineas_con_salto(&texto).collect();
    // El bloque compaction: desde su línea hasta la primera que no empieza con dos espacios y no
    // es vacía (lo que captura la expresión regular del original).
    let bloque: Vec<(&str, bool)> = match lineas
        .iter()
        .position(|(contenido, con_salto)| *contenido == "compaction:" && *con_salto)
    {
        Some(indice) => {
            let mut fin = indice + 1;
            while fin < lineas.len()
                && (lineas[fin].0.starts_with("  ") || lineas[fin].0.is_empty())
            {
                fin += 1;
            }
            lineas[indice + 1..fin].to_vec()
        }
        None => Vec::new(),
    };
    let async_falso = bloque
        .iter()
        .any(|(linea, _)| *linea == "  asyncEnabled: false");
    let mut actuales = None;
    if let Some(posicion) = bloque
        .iter()
        .position(|(contenido, con_salto)| *contenido == "  methodOrder:" && *con_salto)
    {
        let mut lista = Vec::new();
        let mut k = posicion + 1;
        while k < bloque.len() && bloque[k].0.starts_with("    - ") {
            lista.push(bloque[k].0);
            k += 1;
        }
        if !lista.is_empty() {
            actuales = Some(
                lista
                    .iter()
                    .filter_map(|linea| valor_de(linea))
                    .collect::<Vec<String>>(),
            );
        }
    }
    let esperado: Vec<String> = METODOS_COMPACTACION
        .iter()
        .map(|metodo| (*metodo).to_owned())
        .collect();
    let mut cambios: Vec<(&str, String)> = Vec::new();
    if !async_falso {
        cambios.push(("compaction.asyncEnabled", "false".to_owned()));
    }
    if actuales.as_deref() != Some(esperado.as_slice()) {
        cambios.push((
            "compaction.methodOrder",
            json_py::volcar(&json!(METODOS_COMPACTACION)),
        ));
    }
    for (clave, valor) in cambios {
        let mut orden = Command::new(omp_bin);
        orden
            .args(["config", "set", clave, &valor])
            .current_dir(Path::new(config).parent().unwrap_or(Path::new("/")));
        let estado = match corre(orden, Duration::from_secs(60)) {
            Ok(terminado) => {
                if terminado.codigo == Some(0) {
                    format!("→ {valor}")
                } else {
                    let cruda = if terminado.stderr.is_empty() {
                        &terminado.stdout
                    } else {
                        &terminado.stderr
                    };
                    format!("falló: {}", recorta(cruda.trim()))
                }
            }
            Err(FalloHijo::Tiempo) => {
                return Err(format!(
                    "Command {} timed out after 60 seconds",
                    repr_orden(omp_bin, clave, &valor)
                ));
            }
            Err(FalloHijo::NoArranca(error)) => {
                return Err(crate::lectura::error_so(&error, Path::new(omp_bin)));
            }
        };
        let _ = writeln!(std::io::stderr(), "omp-modelos: {clave} {estado}");
    }
    Ok(())
}

/// Recorre las líneas de `texto` con su salto: `(contenido, con_salto)`.
fn lineas_con_salto(texto: &str) -> impl Iterator<Item = (&str, bool)> {
    let mut desplazamiento = 0;
    std::iter::from_fn(move || {
        if desplazamiento >= texto.len() {
            return None;
        }
        let (contenido, con_salto, fin) = match texto[desplazamiento..].find('\n') {
            Some(i) => (
                &texto[desplazamiento..desplazamiento + i],
                true,
                desplazamiento + i + 1,
            ),
            None => (&texto[desplazamiento..], false, texto.len()),
        };
        desplazamiento = fin;
        Some((contenido, con_salto))
    })
}

/// `^    - (\S+)`: el valor de una línea de methodOrder, o `None` si tras «- » hay espacio.
fn valor_de(linea: &str) -> Option<String> {
    let resto = linea.get(6..)?;
    if resto.starts_with(char::is_whitespace) {
        return None;
    }
    resto.split_whitespace().next().map(str::to_owned)
}

fn recorta(texto: &str) -> String {
    texto.chars().take(200).collect()
}

fn repr_orden(omp_bin: &str, clave: &str, valor: &str) -> String {
    format!(
        "[{}, 'config', 'set', {}, {}]",
        py::repr(omp_bin),
        py::repr(clave),
        py::repr(valor)
    )
}

fn es_ejecutable(ruta: &str) -> bool {
    std::fs::metadata(ruta)
        .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
}

/// Lo que dice `--ver` cuando no hay nada que enseñar.
fn sin_catalogo(motivo: &str) -> ExitCode {
    let _ = writeln!(
        std::io::stderr(),
        "omp-modelos: no pude leer el catálogo ({motivo})"
    );
    ExitCode::SUCCESS
}

fn imprimir_modelos(catalogo: &Map<String, Value>, extra: &str, puerto: u16) -> ExitCode {
    let texto = match generar(catalogo, extra, puerto) {
        Ok(texto) => texto,
        Err(motivo) => {
            return sin_catalogo(&motivo);
        }
    };
    let mut stdout = std::io::stdout().lock();
    let _ = writeln!(stdout, "{texto}");
    ExitCode::SUCCESS
}

/// Escribe `config.yml` conservando sus permisos (antes el `os.stat`/`chmod`/`os.replace` común).
///
/// # Errors
///
/// El texto del fallo de lectura de permisos o de escritura, como el `{e}` del original.
fn escribir_config(config: &str, lineas: &[String]) -> Result<(), String> {
    let ruta = Path::new(config);
    let modo = std::fs::metadata(ruta)
        .map_err(|error| crate::lectura::error_so(&error, ruta))?
        .permissions()
        .mode()
        & 0o777;
    let mut temporal = OsString::from(config);
    temporal.push(".tmp");
    let temporal = Path::new(&temporal);
    let mut archivo = std::fs::File::create(temporal)
        .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    archivo
        .write_all(format!("{}\n", lineas.join("\n")).as_bytes())
        .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    std::fs::set_permissions(temporal, std::fs::Permissions::from_mode(modo))
        .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    std::fs::rename(temporal, ruta).map_err(|error| crate::lectura::error_so(&error, ruta))?;
    Ok(())
}

/// El OMP de este Mac: el de bun, el que mantiene Tern o el de su instalador. Sin ninguno, la ruta
/// del primero, que no se puede ejecutar. Es el programa y no la orden que pueda haber delante.
fn programa(home: &str) -> String {
    let candidatos = [
        ".bun/bin/omp",
        "Library/Application Support/Tern/omp/bin/omp",
        ".local/bin/omp",
    ]
    .map(|relativa| format!("{home}/{relativa}"));
    let hallado = candidatos.iter().find(|ruta| es_ejecutable(ruta));
    hallado.unwrap_or(&candidatos[0]).clone()
}

/// `omp-modelos [argumentos…]`: responde la orden o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    match revisar(argumentos, CONOCIDAS, &[]) {
        Revision::Ayuda => {
            let mut salida = std::io::stdout().lock();
            let _ = writeln!(salida, "{AYUDA}");
            return Some(ExitCode::SUCCESS);
        }
        Revision::Desconocida(opcion) => {
            let _ = writeln!(
                std::io::stderr(),
                "omp-modelos: opción desconocida «{opcion}»"
            );
            let mut salida = std::io::stdout().lock();
            let _ = writeln!(salida, "{AYUDA}");
            return Some(ExitCode::from(2));
        }
        // INFALLIBLE: esta orden no pasa opciones con valor a `revisar`.
        Revision::SinValor(_) => return Some(ExitCode::from(2)),
        // `Seguir` es todo en orden; `_` cubre cualquier variante futura del enum.
        _ => {}
    }
    let entorno = Entorno::del_proceso().ok()?;
    let home = entorno.expandir("~");
    let puerto = brida_nucleo::puertos_gestores::puerto(Path::new(&home), "omp");
    let catalogo_ruta = crate::harness_config::ruta_catalogo(&home);
    let config = format!("{home}/.omp/agent/config.yml");
    let agente = format!("{home}/.omp/agent");
    let salida = archivo_de_modelos(&agente);
    let extra = format!("{home}/.omp/agent/models-extra.yml");
    let omp_bin = programa(&home);

    // Declina antes de cualquier efecto lo que el original lee y aquí no se puede repetir.
    let catalogo = leer_catalogo(&catalogo_ruta)?;
    if declina_estados(&config, &extra, &salida, &omp_bin) {
        return None;
    }
    let ver = argumentos.iter().any(|argumento| argumento == "--ver");
    match catalogo {
        Catalogo::Falta(error) => {
            let motivo = crate::lectura::error_so(&error, Path::new(&catalogo_ruta));
            if ver {
                return Some(sin_catalogo(&motivo));
            }
            // El try del original se corta en el primer fallo: los asegurar_* se saltan.
            let _ = writeln!(
                std::io::stderr(),
                "omp-modelos: no pude revisar el modelo por defecto ({motivo})"
            );
            let _ = writeln!(
                std::io::stderr(),
                "omp-modelos: no pude leer el catálogo ({motivo}); dejo models.yml como está"
            );
            Some(ExitCode::SUCCESS)
        }
        Catalogo::Listo(catalogo) => {
            if ver {
                return Some(imprimir_modelos(&catalogo, &extra, puerto));
            }
            let suyo = de_la_persona(&agente, &salida);
            if !suyo && let Err(motivo) = asegurar_ajustes(&catalogo, &config, &omp_bin) {
                let _ = writeln!(
                    std::io::stderr(),
                    "omp-modelos: no pude revisar el modelo por defecto ({motivo})"
                );
            }
            let texto = match generar(&catalogo, &extra, puerto) {
                Ok(texto) => texto,
                Err(motivo) => {
                    let _ = writeln!(
                        std::io::stderr(),
                        "omp-modelos: no pude leer el catálogo ({motivo}); dejo models.yml como está"
                    );
                    return Some(ExitCode::SUCCESS);
                }
            };
            if !Path::new(&agente).is_dir() {
                return Some(ExitCode::SUCCESS); // en este Mac no hay omp
            }
            // FileNotFoundError: aún no hay models.yml.
            let actual = crate::lectura::lee(Path::new(&salida)).unwrap_or_default();
            let texto = if suyo {
                let bloque = bloque_de_brida(&catalogo, &direccion_del_gestor(puerto));
                let Some(junto) = junto_a_los_suyos(&agente, &actual, &bloque) else {
                    let _ = writeln!(
                        std::io::stderr(),
                        "omp-modelos: tus modelos de omp están escritos de otra forma; los dejo como están"
                    );
                    return Some(ExitCode::from(MODELOS_A_MANO));
                };
                junto
            } else {
                texto
            };
            if actual == texto {
                return Some(ExitCode::SUCCESS);
            }
            if let Err(error) = escribir_salida(&salida, &texto) {
                let _ = writeln!(
                    std::io::stderr(),
                    "omp-modelos: no pude escribir {salida} ({error})"
                );
                return Some(ExitCode::from(1));
            }
            Some(ExitCode::SUCCESS)
        }
    }
}

/// Los ajustes de un OMP que lleva Brida. El `try` del original los envuelve todos: el primero que falle corta el resto.
///
/// # Errors
///
/// El texto del primer fallo.
fn asegurar_ajustes(
    catalogo: &Map<String, Value>,
    config: &str,
    omp_bin: &str,
) -> Result<(), String> {
    asegurar_por_defecto(catalogo, config)?;
    asegurar_compactacion(catalogo, config)?;
    asegurar_metodo(config, omp_bin)?;
    // El último: los demás también cambian el archivo cuya huella apunta.
    asegurar_buscador(config, omp_bin)
}

/// Declina antes de cualquier efecto lo que el original lee y aquí no se puede repetir: un
/// `config.yml`, `models-extra.yml` o `models.yml` ilegibles o con UTF-8 inválido, y un `omp`
/// que es directorio (el original revienta al lanzarlo). Un archivo regular o ausente se decide
/// por su permiso de ejecución al lanzarlo, como `os.access` del original.
fn declina_estados(config: &str, extra: &str, salida: &str, omp_bin: &str) -> bool {
    if Path::new(config).exists() && !le_fiel(Path::new(config)) {
        return true;
    }
    if std::fs::metadata(omp_bin).is_ok_and(|meta| meta.is_dir()) {
        return true;
    }
    if Path::new(extra).is_file() && !le_fiel(Path::new(extra)) {
        return true;
    }
    Path::new(salida).exists() && !le_fiel(Path::new(salida))
}

/// Lee un archivo y comprueba que sea UTF-8 válido; `false` si no se puede leer o no lo es.
fn le_fiel(ruta: &Path) -> bool {
    std::fs::read(ruta).is_ok_and(|bytes| std::str::from_utf8(&bytes).is_ok())
}

/// El catálogo leído o su fallo de apertura, como el `json.load` del original.
enum Catalogo {
    /// No hay catálogo: los dos avisas reproducen su `OSError`.
    Falta(std::io::Error),
    /// Catálogo listo para usarse.
    Listo(Map<String, Value>),
}

/// Escribe `models.yml` con un temporal fijo y lo intercambia. Si ya estaba, conserva sus permisos, porque puede llevar
/// claves de la persona, y el enlace que haya en su sitio.
///
/// # Errors
///
/// El texto del fallo de escritura o intercambio.
fn escribir_salida(salida: &str, texto: &str) -> Result<(), String> {
    let previo = std::fs::canonicalize(salida).ok();
    let destino = previo.as_deref().unwrap_or(Path::new(salida));
    let mut temporal = OsString::from(destino);
    temporal.push(".tmp");
    let temporal = Path::new(&temporal);
    let mut archivo = std::fs::File::create(temporal)
        .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    if let Some(permisos) = previo.as_deref().and_then(|ruta| ruta.metadata().ok()) {
        let modo = permisos.permissions().mode() & 0o777;
        std::fs::set_permissions(temporal, std::fs::Permissions::from_mode(modo))
            .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    }
    archivo
        .write_all(texto.as_bytes())
        .map_err(|error| crate::lectura::error_so(&error, temporal))?;
    std::fs::rename(temporal, destino)
        .map_err(|error| crate::lectura::error_so(&error, destino))?;
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::asegurar_por_defecto;
    use serde_json::{Map, Value, json};
    use std::fs;
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::PathBuf;

    /// La carpeta temporal de una prueba, limpia al empezar y fuera del árbol.
    fn carpeta(nombre: &str) -> PathBuf {
        let carpeta = std::env::temp_dir().join(format!(
            "brida-omp-defecto-{}-{}",
            std::process::id(),
            nombre
        ));
        let _ = fs::remove_dir_all(&carpeta);
        fs::create_dir_all(&carpeta).expect("la carpeta de la prueba");
        carpeta
    }

    /// Un catálogo con esos ids, cada entrada con su contexto y más peso que la anterior.
    fn catalogo(ids: &[&str]) -> Map<String, Value> {
        Map::from_iter(ids.iter().enumerate().map(|(peso, id)| {
            (
                (*id).to_owned(),
                json!({"contexto": 65536, "pesos_gib": peso + 1}),
            )
        }))
    }

    #[test]
    fn el_buscador_es_exa_salvo_que_se_eligiera_otro() {
        let pasa = |papeles: Value, relevos: Value| {
            let (p, r) =
                super::con_buscador(papeles.as_object().unwrap(), relevos.as_object().unwrap());
            (p["web"].clone(), r["web"].clone())
        };
        let nada = json!({});
        assert_eq!(
            pasa(nada.clone(), nada.clone()),
            (json!("web/exa"), json!([]))
        );
        assert_eq!(
            pasa(json!({"web": "web/duckduckgo,web/brave"}), nada),
            (json!("web/brave"), json!(["web/exa"]))
        );
        assert_eq!(
            pasa(
                json!({"web": "web/kagi"}),
                json!({"web": ["web/brave", "web/duckduckgo", "web/public"]})
            ),
            (json!("web/kagi"), json!(["web/brave"]))
        );
        assert_eq!(
            pasa(json!({"web": "web/public"}), json!({"web": []})),
            (json!("web/public"), json!([]))
        );
    }

    #[test]
    fn una_forma_de_papeles_desconocida_no_se_toca() {
        let vale = |texto: &str| {
            super::papeles_en_bloque(&texto.lines().map(str::to_owned).collect::<Vec<_>>())
        };
        for conocida in [
            "",
            "a: 1",
            "modelRoles:",
            "modelRoles:\n  # nota\n  \"web\": x\n  smol: y",
        ] {
            assert!(vale(conocida), "{conocida}");
        }
        for otra in [
            "modelRoles: {smol: x}",
            "\"modelRoles\":\n  smol: x",
            "modelRoles:\n    smol: x",
            "modelRoles:\n  \"default\": x",
        ] {
            assert!(!vale(otra), "{otra}");
        }
    }

    #[test]
    fn el_default_del_catalogo_se_conserva_sin_dos_puntos() {
        // Un `default` sin `:nivel` cuyo id está en el catálogo se respeta; el valor con
        // nivel también se conserva por la parte del id antes de los dos puntos.
        let carpeta = carpeta("conserva");
        let catalogo = catalogo(&["bonsai2-27b"]);
        for (nombre, valor) in [
            ("sin-nivel", "local-mcode/bonsai2-27b"),
            ("con-nivel", "local-mcode/bonsai2-27b:medium"),
        ] {
            let ruta = carpeta.join(format!("config-{nombre}.yml"));
            let texto = format!("modelRoles:\n  default: {valor}\n");
            fs::write(&ruta, &texto).expect("escribir el config");
            asegurar_por_defecto(&catalogo, &ruta.to_string_lossy())
                .expect("un catálogo fiel no falla");
            assert_eq!(
                fs::read_to_string(&ruta).expect("releer"),
                texto,
                "el default del catálogo no se toca"
            );
        }
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn el_default_retirado_se_repone_con_sus_permisos() {
        // Un `default` que apunta a un modelo fuera del catálogo se repone al de más peso,
        // conservando los permisos del archivo.
        let carpeta = carpeta("repone");
        let catalogo = catalogo(&["inventado-3b", "inventado-9b"]);
        let ruta = carpeta.join("config.yml");
        fs::write(&ruta, "modelRoles:\n  default: local-mcode/retirado-9b\n").expect("escribir");
        fs::set_permissions(&ruta, fs::Permissions::from_mode(0o600)).expect("permisos");
        asegurar_por_defecto(&catalogo, &ruta.to_string_lossy())
            .expect("un catálogo fiel no falla");
        assert_eq!(
            fs::read_to_string(&ruta).expect("releer"),
            "modelRoles:\n  default: local-mcode/inventado-9b\n",
            "el default retirado se repone con uno instalado"
        );
        let modo = fs::metadata(&ruta).expect("metadata").permissions().mode() & 0o777;
        assert_eq!(modo, 0o600, "la reescritura conserva los permisos");
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn el_default_falta_se_inserta_y_el_ajeno_se_respeta() {
        let carpeta = carpeta("inserta");
        let catalogo = catalogo(&["inventado-3b", "inventado-9b"]);
        // Sin bloque modelRoles: se crea al principio con el modelo por omisión.
        let ruta = carpeta.join("config.yml");
        fs::write(&ruta, "theme: oscuro\n").expect("escribir");
        asegurar_por_defecto(&catalogo, &ruta.to_string_lossy())
            .expect("un catálogo fiel no falla");
        assert_eq!(
            fs::read_to_string(&ruta).expect("releer"),
            "modelRoles:\n  default: local-mcode/inventado-9b\ntheme: oscuro\n",
            "el default que falta se inserta al principio"
        );
        // Un default ajeno (no local-mcode/) se respeta tal cual.
        let ajeno = carpeta.join("ajeno.yml");
        let texto = "modelRoles:\n  default: openai-codex/gpt-5.3-codex\n";
        fs::write(&ajeno, texto).expect("escribir");
        asegurar_por_defecto(&catalogo, &ajeno.to_string_lossy())
            .expect("un catálogo fiel no falla");
        assert_eq!(
            fs::read_to_string(&ajeno).expect("releer"),
            texto,
            "el default ajeno se respeta"
        );
        // Sin config.yml: el original sale sin tocar nada (FileNotFoundError).
        let ausente = carpeta.join("ausente.yml");
        asegurar_por_defecto(&catalogo, &ausente.to_string_lossy())
            .expect("un catálogo fiel no falla");
        assert!(!ausente.exists(), "un config ausente no se crea");
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn los_proveedores_de_la_persona_se_conservan() {
        let bloque = ["  local-mcode:", "    models:"].map(str::to_owned);
        let pasa = |texto: &str| super::con_los_de_brida(texto, &bloque);
        let suyo = "# mío\nproviders:\n    otro:\n        apiKey: x\n\n    # nota\n    más:\n        api: y\nproviderIcons:\n  a: b\n";
        let junto = pasa(suyo).expect("se entiende");
        assert_eq!(junto.replace("    local-mcode:\n      models:\n", ""), suyo);
        assert_eq!(pasa(&junto).as_deref(), Some(junto.as_str()));
        assert_eq!(
            pasa("providers:\n  local-mcode:\n    baseUrl: viejo\n\n  # nota\n  otro:\n    a: b\n")
                .as_deref(),
            Some("providers:\n  local-mcode:\n    models:\n\n  # nota\n  otro:\n    a: b\n")
        );
        assert_eq!(
            pasa("---\na: b").as_deref(),
            Some("---\na: b\nproviders:\n  local-mcode:\n    models:\n")
        );
        for otra in [
            "providers: {otro: {}}\n",
            "{providers: {}}\n",
            "suelto\n",
            "providers:\n\totro:\n",
            "providers:\nproviders:\n",
            "a: b\n---\nc: d\n",
        ] {
            assert_eq!(pasa(otra), None, "{otra}");
        }
    }

    #[test]
    fn el_programa_es_el_de_la_persona_antes_que_el_de_tern() {
        let casa = carpeta("programa");
        let hogar = casa.to_string_lossy().into_owned();
        assert!(!super::es_ejecutable(&super::programa(&hogar)), "ninguno");
        for relativa in [
            ".local/bin/omp",
            "Library/Application Support/Tern/omp/bin/omp",
            ".bun/bin/omp",
        ] {
            let ruta = casa.join(relativa);
            fs::create_dir_all(ruta.parent().expect("con carpeta")).expect("crear");
            fs::write(&ruta, "").expect("escribir");
            fs::set_permissions(&ruta, fs::Permissions::from_mode(0o755)).expect("permisos");
            assert_eq!(super::programa(&hogar), ruta.to_string_lossy());
        }
        fs::remove_dir_all(&casa).expect("limpiar");
    }
}
