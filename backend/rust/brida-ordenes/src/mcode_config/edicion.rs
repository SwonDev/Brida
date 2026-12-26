//! Transformaciones puras sobre las líneas de `~/.minimax/config.yaml` para `mcode-config`.
//!
//! No realiza E/S ni toca el sistema de archivos: recibe el texto del archivo y el catálogo de
//! modelos locales y devuelve el nuevo contenido junto con el resumen de cambios y los modelos que
//! quedasen sin declarar.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::LazyLock;

use brida_nucleo::{json_py, puertos_gestores};
use regex::Regex;
use serde_json::{Map, Value, json};

/// Identificador del proveedor local en `custom_provider`.
pub(crate) const ID_PROVEEDOR: &str = "local";

/// Ventana de contexto por omisión si el catálogo no declara una válida.
const CONTEXTO_DEFECTO: i64 = 32_768;

/// Especificación de un modelo en `modelos-locales.json`.
pub(crate) type Spec = Map<String, Value>;

/// Catálogo de modelos locales válidos, ordenado por identificador.
pub(crate) type Catalogo = BTreeMap<String, Spec>;

/// El puerto del gestor y los que Brida puede haber dejado escritos (`puertos_gestores.suyos`).
pub(crate) struct Puerto {
    actual: u16,
    suyos: BTreeSet<u16>,
}

impl Puerto {
    pub(crate) fn del_gestor(home: &Path) -> Self {
        Self {
            actual: puertos_gestores::puerto(home, "mcode"),
            suyos: puertos_gestores::suyos(home, "mcode"),
        }
    }

    fn url(&self) -> String {
        format!("http://127.0.0.1:{}/v1", self.actual)
    }
}

/// Plantilla del proveedor local, con `{URL}` por la dirección del gestor. `models:` se incluye vacío
/// como ancla para insertar los modelos.
const BLOQUE_PROVEEDOR: &str = concat!(
    "  local:\n",
    "    name: Modelos locales (mcode-servidor)\n",
    "    kind: custom\n",
    "    enabled: true\n",
    "    api: openai-completions\n",
    "    options:\n",
    "      apiKey: local\n",
    "      baseURL: {URL}\n",
    "      authMode: api-key\n",
    "    # Se mantienen en la raíz por compatibilidad: mcode las ignora, pero algún\n",
    "    # script de fuera (o una versión vieja) puede leerlas de aquí.\n",
    "    baseUrl: {URL}\n",
    "    apiKey: local\n",
    "    models:\n",
);

/// Modalidades de entrada y salida que habilitan el paso de imágenes al modelo.
const MODALIDADES_VISION: [&str; 3] = [
    "        modalities:\n",
    "          input: [text, image]\n",
    "          output: [text]\n",
];

/// Dialecto de razonamiento por modelo (`compat` en `config.yaml`).
const COMPAT_MODELOS: &[(&str, &[(&str, &str)])] = &[
    ("bonsai2-27b", &[("thinkingFormat", "qwen-chat-template")]),
    ("mimo-v2.6-9b", &[("thinkingFormat", "qwen-chat-template")]),
    ("lfm3-1.7b", &[("thinkingFormat", "qwen-chat-template")]),
    ("lfm3-vl-2b", &[("thinkingFormat", "qwen-chat-template")]),
    (
        "sensenova-loop-9b",
        &[("thinkingFormat", "qwen-chat-template")],
    ),
    ("ornith-1.5-9b", &[("thinkingFormat", "qwen-chat-template")]),
    (
        "qwen3.6-35b-a3b-uncensored",
        &[("thinkingFormat", "qwen-chat-template")],
    ),
];

/// Bloque de búsqueda diferida de herramientas MCP.
const BLOQUE_TOOL_SEARCH: &str = concat!(
    "mcpToolSearch:\n",
    "  enabled: true\n",
    "  modelWhitelist:\n",
    "    - '*'\n",
    "  thresholdPct: 0.05\n",
);

/// Bloque de agente por defecto que apaga el `web_search` propietario de `MiniMax`.
const BLOQUE_AGENTE: &str = concat!(
    "agents:\n",
    "  default:\n",
    "    features:\n",
    "      webSearch: false\n",
);

static RE_MODELO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^      (\S+):\s*$").ok());
static RE_CONTEXTO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^          context:\s*(\d+)\s*$").ok());
static RE_SALIDA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^          output:\s*(\d+)\s*$").ok());
static RE_VENTANA_DEFECTO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^defaultModelContextWindow:\s*(\d+)\s*$").ok());
/// Resultado de aplicar todas las comprobaciones y reparaciones sobre `config.yaml`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ResultadoEdicion {
    /// No hacía falta ningún cambio; no debe tocarse el archivo.
    SinCambios,
    /// El bloque del proveedor local existe pero carece de la sección `models:`.
    FaltaBloqueModels,
    /// Hay cambios pendientes de validar y escribir (o mostrar en modo `--ver`).
    Editado {
        /// Contenido completo resultante de `config.yaml`.
        nuevo: String,
        /// Lista ordenada de descripciones breves de cada cambio aplicado.
        cambios: Vec<String>,
        /// Identificadores del catálogo que siguieran sin aparecer declarados tras editar.
        descuadran: Vec<String>,
    },
}

/// Rango `[inicio, fin)` de las líneas interiores de un sub-bloque de modelo.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Subbloque {
    pub(crate) ident: String,
    pub(crate) inicio: usize,
    pub(crate) fin: usize,
}

/// Campo numérico dentro de `limit:` que se sincroniza con `ventana(spec)`.
#[derive(Clone, Copy)]
enum CampoLimite {
    Contexto,
    Salida,
}

/// Divide `texto` en líneas conservando el `\n` final y normalizando `\r\n` y `\r` como `readlines`.
pub(crate) fn lineas_con_salto(texto: &str) -> Vec<String> {
    let normalizado = if texto.contains('\r') {
        texto.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        texto.to_owned()
    };
    normalizado
        .split_inclusive('\n')
        .map(str::to_owned)
        .collect()
}

/// Línea sin su salto final `\n` (equivalente a `l.rstrip("\n")` por línea).
pub(crate) fn sin_salto(linea: &str) -> &str {
    linea.strip_suffix('\n').unwrap_or(linea)
}

/// Captura el grupo 1 de un patrón ya compilado.
fn captura1<'a>(re: &LazyLock<Option<Regex>>, texto: &'a str) -> Option<&'a str> {
    re.as_ref()
        .and_then(|r| r.captures(texto))
        .and_then(|c| c.get(1))
        .map(|m| m.as_str())
}

/// Trunca un flotante finito en `[-2^63, 2^63)` a `i64` como `int(float)` sin pasar por texto.
fn flotante_a_i64(valor: f64) -> Option<i64> {
    const MIN_F64: f64 = -9_223_372_036_854_775_808.0;
    const MAX_EXCL_F64: f64 = 9_223_372_036_854_775_808.0;
    let truncado = valor.trunc();
    if !(MIN_F64..MAX_EXCL_F64).contains(&truncado) {
        return None;
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        reason = "rango [-2^63, 2^63) comprobado tras truncar a entero"
    )]
    Some(truncado as i64)
}

/// Convierte un valor JSON a entero con la semántica de `int()` de Python.
fn valor_entero(valor: &Value) -> Option<i64> {
    match valor {
        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().and_then(flotante_a_i64)),
        Value::Bool(b) => Some(i64::from(*b)),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

/// Ventana efectiva de contexto (y salida máxima) para mcode.
pub(crate) fn ventana(spec: &Spec) -> i64 {
    let valor = spec
        .get("ventana_harness")
        .filter(|v| json_py::verdadero(Some(v)))
        .or_else(|| spec.get("contexto"));
    valor.and_then(valor_entero).unwrap_or(CONTEXTO_DEFECTO)
}

/// Indica si el catálogo declara visión (`Some(true)`), sin visión (`Some(false)`) o no aplica.
fn tiene_vision(catalogo: &Catalogo, ident: &str) -> Option<bool> {
    catalogo
        .get(ident)
        .filter(|s| !s.is_empty())
        .map(|s| json_py::verdadero(s.get("vision")))
}

/// Busca el índice de `    models:` perteneciente al proveedor `local` (sin invadir otros).
fn indice_bloque_models(lineas: &[String]) -> Option<usize> {
    let cabecera_local = format!("  {ID_PROVEEDOR}:");
    let inicio_prov = lineas.iter().position(|l| sin_salto(l) == cabecera_local)?;
    for (j, linea) in lineas.iter().enumerate().skip(inicio_prov + 1) {
        if !linea.trim().is_empty() && !linea.starts_with("   ") {
            break;
        }
        if sin_salto(linea) == "    models:" {
            return Some(j);
        }
    }
    None
}

/// Líneas YAML de un modelo nuevo bajo `local.models`.
pub(crate) fn entrada_modelo(ident: &str, spec: &Spec) -> Vec<String> {
    let limite = ventana(spec);
    let mut lineas = vec![format!("      {ident}:\n")];
    if let Some(nombre) = spec.get("nombre").filter(|v| json_py::verdadero(Some(v))) {
        lineas.push(format!("        name: {}\n", json_py::volcar(nombre)));
    }
    lineas.extend([
        "        reasoning: true\n".to_owned(),
        "        thinking_config:\n".to_owned(),
        "          mode: switchable\n".to_owned(),
        "          default_value: 'true'\n".to_owned(),
        "        limit:\n".to_owned(),
        format!("          context: {limite}\n"),
        format!("          output: {limite}\n"),
        "        tool_call: true\n".to_owned(),
    ]);
    if json_py::verdadero(spec.get("vision")) {
        lineas.push("        attachment: true\n".to_owned());
        lineas.extend(MODALIDADES_VISION.iter().map(|l| (*l).to_owned()));
    }
    lineas
}

/// Identificadores ya declarados bajo el bloque `models:` del proveedor local.
pub(crate) fn modelos_declarados(lineas: &[String]) -> BTreeSet<String> {
    let cabecera_local = format!("  {ID_PROVEEDOR}:");
    let mut dentro_prov = false;
    let mut dentro_models = false;
    let mut ids = BTreeSet::new();
    for linea in lineas {
        if sin_salto(linea) == cabecera_local {
            dentro_prov = true;
            continue;
        }
        if dentro_prov && !linea.trim().is_empty() && !linea.starts_with("   ") {
            break;
        }
        if dentro_prov && sin_salto(linea) == "    models:" {
            dentro_models = true;
            continue;
        }
        if dentro_models {
            if let Some(ident) = captura1(&RE_MODELO, sin_salto(linea)) {
                ids.insert(ident.to_owned());
            } else if !linea.trim().is_empty() && !linea.starts_with("        ") {
                break;
            }
        }
    }
    ids
}

/// Sub-bloques de modelos del proveedor local en su orden de aparición.
///
/// El rango `[inicio, fin)` excluye la cabecera `      <id>:` y la cabecera del siguiente modelo.
pub(crate) fn subloques_modelo(lineas: &[String]) -> Vec<Subbloque> {
    let Some(idx_models) = indice_bloque_models(lineas) else {
        return Vec::new();
    };
    let mut bloques: Vec<Subbloque> = Vec::new();
    let mut actual: Option<usize> = None;
    for (k, linea) in lineas.iter().enumerate().skip(idx_models + 1) {
        if !linea.trim().is_empty() && !linea.starts_with("      ") {
            if let Some(pos) = actual {
                bloques[pos].fin = k;
            }
            break;
        }
        if let Some(ident) = captura1(&RE_MODELO, sin_salto(linea)) {
            if let Some(pos) = actual {
                bloques[pos].fin = k;
            }
            if let Some(pos) = bloques.iter().position(|b| b.ident == ident) {
                bloques[pos].inicio = k + 1;
                bloques[pos].fin = lineas.len();
                actual = Some(pos);
            } else {
                bloques.push(Subbloque {
                    ident: ident.to_owned(),
                    inicio: k + 1,
                    fin: lineas.len(),
                });
                actual = Some(bloques.len() - 1);
            }
        }
    }
    bloques
}

/// Formatea un mapa `compat` exactamente como `str(dict)` en Python (`{'k': 'v'}`).
fn formato_compat_py(pares: &[(&str, &str)]) -> String {
    let cuerpo: Vec<String> = pares
        .iter()
        .map(|(k, v)| format!("{}: {}", crate::py::repr(k), crate::py::repr(v)))
        .collect();
    format!("{{{}}}", cuerpo.join(", "))
}

/// Actualiza `limit.context` o `limit.output` en los bloques ya declarados.
fn actualizar_limite(
    lineas: &mut [String],
    bloques: &[Subbloque],
    catalogo: &Catalogo,
    campo: CampoLimite,
    cambios: &mut Vec<String>,
) {
    let (re, clave_yaml, etiqueta) = match campo {
        CampoLimite::Contexto => (&RE_CONTEXTO, "context", "contexto"),
        CampoLimite::Salida => (&RE_SALIDA, "output", "salida"),
    };
    for bloque in bloques {
        let Some(spec) = catalogo.get(&bloque.ident) else {
            continue;
        };
        if matches!(campo, CampoLimite::Contexto) && spec.is_empty() {
            continue;
        }
        let objetivo = ventana(spec);
        for linea in &mut lineas[bloque.inicio..bloque.fin] {
            if let Some(crudo) = captura1(re, sin_salto(linea))
                && crudo.parse::<i64>().ok() != Some(objetivo)
            {
                cambios.push(format!("{}: {etiqueta} {crudo} → {objetivo}", bloque.ident));
                *linea = format!("          {clave_yaml}: {objetivo}\n");
                break;
            }
        }
    }
}

/// Inserta o actualiza `name:` justo tras la cabecera de cada modelo ya declarado.
fn actualizar_nombres(lineas: &mut Vec<String>, catalogo: &Catalogo, cambios: &mut Vec<String>) {
    for bloque in subloques_modelo(lineas).into_iter().rev() {
        let Some(nombre_val) = catalogo
            .get(&bloque.ident)
            .and_then(|s| s.get("nombre"))
            .filter(|v| json_py::verdadero(Some(v)))
        else {
            continue;
        };
        let linea_nueva = format!("        name: {}\n", json_py::volcar(nombre_val));
        let nombre_txt = crate::py::texto_de(Some(nombre_val));
        let actual = (bloque.inicio..bloque.fin).find(|&k| lineas[k].starts_with("        name:"));
        match actual {
            None => {
                lineas.insert(bloque.inicio, linea_nueva);
                cambios.push(format!("{}: nombre «{nombre_txt}»", bloque.ident));
            }
            Some(k) if lineas[k] != linea_nueva => {
                lineas[k] = linea_nueva;
                cambios.push(format!("{}: nombre «{nombre_txt}»", bloque.ident));
            }
            Some(_) => {}
        }
    }
}

/// Añade o retira `attachment: true` y `modalities:` según el campo `vision` del catálogo.
fn actualizar_vision(lineas: &mut Vec<String>, catalogo: &Catalogo, cambios: &mut Vec<String>) {
    for bloque in subloques_modelo(lineas).into_iter().rev() {
        if tiene_vision(catalogo, &bloque.ident) != Some(true)
            || (bloque.inicio..bloque.fin).any(|k| lineas[k].contains("attachment:"))
        {
            continue;
        }
        lineas.insert(bloque.fin, "        attachment: true\n".to_owned());
        cambios.push(format!("{}: visión declarada", bloque.ident));
    }

    for bloque in subloques_modelo(lineas).into_iter().rev() {
        if tiene_vision(catalogo, &bloque.ident) != Some(true)
            || (bloque.inicio..bloque.fin).any(|k| sin_salto(&lineas[k]) == "        modalities:")
        {
            continue;
        }
        lineas.splice(
            bloque.fin..bloque.fin,
            MODALIDADES_VISION.iter().map(|l| (*l).to_owned()),
        );
        cambios.push(format!(
            "{}: entrada de imagen declarada (modalities)",
            bloque.ident
        ));
    }

    for bloque in subloques_modelo(lineas).into_iter().rev() {
        if tiene_vision(catalogo, &bloque.ident) != Some(false) {
            continue;
        }
        for k in (bloque.inicio..bloque.fin).rev() {
            if sin_salto(&lineas[k]) == "        attachment: true" {
                lineas.remove(k);
                cambios.push(format!("{}: sin visión", bloque.ident));
            } else if sin_salto(&lineas[k]) == "        modalities:" {
                let mut fin_mod = k + 1;
                while fin_mod < lineas.len() && lineas[fin_mod].starts_with("          ") {
                    fin_mod += 1;
                }
                lineas.drain(k..fin_mod);
                cambios.push(format!("{}: sin entrada de imagen", bloque.ident));
            }
        }
    }
}

/// Añade el bloque `compat:` en los modelos que necesitan un dialecto concreto de razonamiento.
fn actualizar_compat(lineas: &mut Vec<String>, cambios: &mut Vec<String>) {
    for bloque in subloques_modelo(lineas).into_iter().rev() {
        let Some((_, compat)) = COMPAT_MODELOS
            .iter()
            .find(|(id, _)| *id == bloque.ident.as_str())
        else {
            continue;
        };
        if (bloque.inicio..bloque.fin).any(|k| sin_salto(&lineas[k]) == "        compat:") {
            continue;
        }
        let mut inserto = vec!["        compat:\n".to_owned()];
        inserto.extend(compat.iter().map(|(k, v)| format!("          {k}: {v}\n")));
        lineas.splice(bloque.fin..bloque.fin, inserto);
        cambios.push(format!(
            "{}: compat {}",
            bloque.ident,
            formato_compat_py(compat)
        ));
    }
}

/// Pone al día contexto, salida, nombre, visión y `compat` en los modelos ya declarados.
pub(crate) fn actualizar_existentes(lineas: &mut Vec<String>, catalogo: &Catalogo) -> Vec<String> {
    let mut cambios = Vec::new();
    let bloques = subloques_modelo(lineas);
    actualizar_limite(
        lineas,
        &bloques,
        catalogo,
        CampoLimite::Contexto,
        &mut cambios,
    );
    actualizar_limite(
        lineas,
        &bloques,
        catalogo,
        CampoLimite::Salida,
        &mut cambios,
    );
    actualizar_nombres(lineas, catalogo, &mut cambios);
    actualizar_vision(lineas, catalogo, &mut cambios);
    actualizar_compat(lineas, &mut cambios);
    cambios
}

/// Añade una sección de primer nivel al final si no existe una línea con ese prefijo.
fn asegurar_seccion(
    lineas: &mut Vec<String>,
    prefijo: &str,
    bloque: &str,
    mensaje: &str,
) -> Vec<String> {
    if lineas.iter().any(|l| l.starts_with(prefijo)) {
        return Vec::new();
    }
    if let Some(ultima) = lineas.last_mut()
        && !ultima.ends_with('\n')
    {
        ultima.push('\n');
    }
    lineas.extend(lineas_con_salto(bloque));
    vec![mensaje.to_owned()]
}

/// Sincroniza `defaultModelContextWindow` con la ventana del modelo local por defecto.
pub(crate) fn sincronizar_ventana_por_defecto(
    lineas: &mut [String],
    catalogo: &Catalogo,
) -> Vec<String> {
    let defecto = lineas
        .iter()
        .find(|l| l.starts_with("defaultModel:"))
        .and_then(|l| l.split_once(':'))
        .map_or("", |(_, v)| v.trim());
    let prefijo = format!("custom_provider:{ID_PROVEEDOR}/");
    let Some(ident) = defecto.strip_prefix(&prefijo) else {
        return Vec::new();
    };
    let Some(spec) = catalogo.get(ident).filter(|s| !s.is_empty()) else {
        return Vec::new();
    };
    let ctx = ventana(spec);
    for linea in lineas.iter_mut() {
        if let Some(crudo) = captura1(&RE_VENTANA_DEFECTO, sin_salto(linea)) {
            if crudo.parse::<i64>().ok() == Some(ctx) {
                return Vec::new();
            }
            let mensaje = format!("ventana del modelo por defecto {crudo} → {ctx}");
            *linea = format!("defaultModelContextWindow: {ctx}\n");
            return vec![mensaje];
        }
    }
    Vec::new()
}

/// `actualizar_puerto(lineas)`: el gestor puede haberse mudado. Una dirección que no puso Brida se
/// queda como está.
fn actualizar_puerto(lineas: &mut [String], puerto: &Puerto) -> Vec<String> {
    static RE_URL: LazyLock<Option<Regex>> = LazyLock::new(|| {
        Regex::new(r"^( +base(?:URL|Url): )http://127\.0\.0\.1:([0-9]+)/v1\s*$").ok()
    });
    let cabecera = format!("  {ID_PROVEEDOR}:");
    let mut cambio = None;
    for linea in lineas
        .iter_mut()
        .skip_while(|l| sin_salto(l) != cabecera)
        .skip(1)
    {
        let fuera = !linea.trim().is_empty() && !linea.starts_with("   ");
        if fuera || sin_salto(linea) == "    models:" {
            break;
        }
        let Some(partes) = RE_URL.as_ref().and_then(|re| re.captures(linea)) else {
            continue;
        };
        let (Some(clave), Some(anterior)) = (partes.get(1), partes.get(2)) else {
            continue;
        };
        let nueva = format!("{}{}\n", clave.as_str(), puerto.url());
        if nueva != *linea
            && anterior
                .as_str()
                .parse()
                .is_ok_and(|p| puerto.suyos.contains(&p))
        {
            cambio = Some(anterior.as_str().to_owned());
            *linea = nueva;
        }
    }
    cambio.map_or_else(Vec::new, |anterior| {
        vec![format!("puerto {anterior} → {}", puerto.actual)]
    })
}

/// Ejecuta el flujo completo de reparación de `config.yaml` en memoria. Sin `mcp` (no se entiende `mcp.json`, donde iría
/// Exa) el buscador de mcode se queda como está: es el único que habría.
pub(crate) fn aplicar(
    contenido: &str,
    catalogo: &Catalogo,
    puerto: &Puerto,
    mcp: Option<&Map<String, Value>>,
) -> ResultadoEdicion {
    let mut lineas = lineas_con_salto(contenido);
    if let Some(ultima) = lineas.last_mut()
        && !ultima.ends_with('\n')
    {
        ultima.push('\n');
    }
    let mut cambios = Vec::new();

    let cabecera_local = format!("  {ID_PROVEEDOR}:");
    if !lineas.iter().any(|l| sin_salto(l) == cabecera_local) {
        let idx = lineas
            .iter()
            .position(|l| l.starts_with("provider:"))
            .unwrap_or(lineas.len());
        lineas.splice(
            idx..idx,
            lineas_con_salto(&BLOQUE_PROVEEDOR.replace("{URL}", &puerto.url())),
        );
        cambios.push(format!("proveedor «{ID_PROVEEDOR}» añadido"));
    }

    let ya = modelos_declarados(&lineas);
    let faltan: Vec<(&String, &Spec)> = catalogo
        .iter()
        .filter(|(ident, _)| !ya.contains(ident.as_str()))
        .collect();
    if !faltan.is_empty() {
        let Some(idx) = indice_bloque_models(&lineas) else {
            return ResultadoEdicion::FaltaBloqueModels;
        };
        let mut j = idx + 1;
        while j < lineas.len() && (lineas[j].trim().is_empty() || lineas[j].starts_with("      ")) {
            j += 1;
        }
        let mut inserto = Vec::new();
        for (ident, spec) in &faltan {
            inserto.extend(entrada_modelo(ident, spec));
        }
        lineas.splice(j..j, inserto);
        cambios.push(format!("{} modelos añadidos", faltan.len()));
    }

    cambios.extend(actualizar_existentes(&mut lineas, catalogo));
    cambios.extend(actualizar_puerto(&mut lineas, puerto));
    cambios.extend(asegurar_seccion(
        &mut lineas,
        "mcpToolSearch:",
        BLOQUE_TOOL_SEARCH,
        "búsqueda diferida de herramientas MCP activada",
    ));
    if mcp.is_some() {
        cambios.extend(asegurar_seccion(
            &mut lineas,
            "agents:",
            BLOQUE_AGENTE,
            "web_search de MiniMax apagado (la búsqueda va por el MCP de Exa)",
        ));
    }
    cambios.extend(sincronizar_ventana_por_defecto(&mut lineas, catalogo));

    if cambios.is_empty() {
        return ResultadoEdicion::SinCambios;
    }

    let nuevo = lineas.concat();
    let declarados = modelos_declarados(&lineas_con_salto(&nuevo));
    let descuadran = catalogo
        .keys()
        .filter(|ident| !declarados.contains(ident.as_str()))
        .cloned()
        .collect();

    ResultadoEdicion::Editado {
        nuevo,
        cambios,
        descuadran,
    }
}

/// Lo que delata a Exa entre los servidores MCP de la persona.
const DE_EXA: &[&str] = &["mcp.exa.ai", "exa-mcp"];

/// Lo que delata a otro buscador web. «brave» a secas es también el navegador.
const OTROS_BUSCADORES: &[&str] = &[
    "web-search",
    "web_search",
    "websearch",
    "brave-search",
    "server-brave",
    "search.brave.com",
    "tavily",
    "kagi",
    "serpapi",
    "serper",
    "searx",
    "perplexity",
    "firecrawl",
];

/// `mcp.json` a partir de su texto, vacío si no existe; `None` si no se entiende.
pub(super) fn leer_mcp(actual: Option<&str>) -> Option<Map<String, Value>> {
    let Some(texto) = actual else {
        return Some(Map::new());
    };
    match json_py::analizar(texto).ok()? {
        Value::Object(datos) if datos.get("mcpServers").is_none_or(Value::is_object) => Some(datos),
        _ => None,
    }
}

/// Si el nombre, la dirección, la orden o los argumentos de un servidor MCP contienen alguno de `textos`.
fn menciona(nombre: &str, servidor: &Value, textos: &[&str]) -> bool {
    let argumentos = servidor.get("args").and_then(Value::as_array);
    [servidor.get("url"), servidor.get("command")]
        .into_iter()
        .flatten()
        .chain(argumentos.into_iter().flatten())
        .filter_map(Value::as_str)
        .chain([nombre])
        .map(str::to_lowercase)
        .any(|parte| textos.iter().any(|texto| parte.contains(texto)))
}

/// Si mcode tiene ya un buscador o hay que proponerle Exa.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Buscador {
    Falta,
    Resuelto,
}

/// Si `config.yaml` apaga el buscador de mcode: una línea con sangría `webSearch: false`, con o sin comentario.
pub(super) fn buscador_apagado(config: &str) -> bool {
    config.lines().any(|linea| {
        linea.starts_with(char::is_whitespace)
            && linea
                .trim_start()
                .strip_prefix("webSearch:")
                .and_then(|resto| resto.trim_start().strip_prefix("false"))
                .map(str::trim_start)
                .is_some_and(|resto| resto.is_empty() || resto.starts_with('#'))
    })
}

/// Los cambios de `mcp.json` y su texto nuevo, o `None` si no hay que tocarlo.
///
/// El MCP `duckduckgo` sale siempre: sus enlaces no se podían abrir. Exa entra en su lugar si estaba encendido, o si a
/// mcode le falta buscador y no hay otro encendido. Una Exa apagada es decisión de la persona. Los demás servidores no se
/// tocan.
pub(super) fn buscador_mcp(
    mut datos: Map<String, Value>,
    buscador: Buscador,
) -> Option<(Vec<String>, String)> {
    let mut quedan = datos
        .get("mcpServers")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    let enciende = |servidor: &Value| servidor.get("enabled") != Some(&Value::Bool(false));
    let (mut retirados, mut encendido) = (false, false);
    quedan.retain(|nombre, servidor| {
        let sale = menciona(nombre, servidor, &["duckduckgo"]);
        retirados |= sale;
        encendido |= sale && enciende(servidor);
        !sale
    });
    let mut cambios = Vec::new();
    if retirados {
        cambios.push("buscador DuckDuckGo retirado".to_owned());
    }
    let hay_otro = quedan.iter().any(|(nombre, servidor)| {
        nombre == "exa"
            || menciona(nombre, servidor, DE_EXA)
            || (enciende(servidor) && menciona(nombre, servidor, OTROS_BUSCADORES))
    });
    if (encendido || buscador == Buscador::Falta) && !hay_otro {
        quedan.insert(
            "exa".to_owned(),
            json!({"type": "http", "url": "https://mcp.exa.ai/mcp", "enabled": true}),
        );
        cambios.push("buscador Exa añadido".to_owned());
    }
    if cambios.is_empty() {
        return None;
    }
    datos.insert("mcpServers".to_owned(), Value::Object(quedan));
    let mut nuevo = json_py::volcar_con_sangria(&Value::Object(datos), 2);
    nuevo.push('\n');
    Some((cambios, nuevo))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn duckduckgo_se_cambia_por_exa_y_lo_demas_se_queda() {
        let leer = |texto: &str| leer_mcp(Some(texto)).unwrap();
        let actual =
            r#"{"mcpServers": {"busca": {"args": ["DuckDuckGo-mcp"]}, "otro": {"command": "x"}}}"#;
        let (cambios, nuevo) = buscador_mcp(leer(actual), Buscador::Resuelto).unwrap();
        assert_eq!(cambios.len(), 2);
        let servidores = &json_py::analizar(&nuevo).unwrap()["mcpServers"];
        assert_eq!(servidores["otro"]["command"], "x");
        assert_eq!(servidores["exa"]["url"], "https://mcp.exa.ai/mcp");
        assert!(servidores.get("busca").is_none());
        assert_eq!(buscador_mcp(leer(&nuevo), Buscador::Falta), None);
        assert_eq!(buscador_mcp(Map::new(), Buscador::Resuelto), None);
        assert!(buscador_mcp(Map::new(), Buscador::Falta).is_some());
        let kagi = r#"{"mcpServers": {"k": {"command": "uvx", "args": ["kagimcp"]}}}"#;
        assert_eq!(buscador_mcp(leer(kagi), Buscador::Falta), None);
        assert!(
            ["{roto", "[]", r#"{"mcpServers": []}"#]
                .iter()
                .all(|t| leer_mcp(Some(t)).is_none())
        );
    }

    fn de_fabrica() -> Puerto {
        Puerto {
            actual: 8790,
            suyos: BTreeSet::from([8790]),
        }
    }

    #[test]
    fn la_direccion_sigue_al_gestor_y_la_de_la_persona_se_queda() {
        let puerto = Puerto {
            actual: 8930,
            suyos: BTreeSet::from([8790, 8930]),
        };
        let texto = "custom_provider:\n  local:\n    options:\n      baseURL: http://127.0.0.1:8790/v1\n    baseUrl: http://127.0.0.1:1234/v1\n    models:\n  otro:\n    baseUrl: http://127.0.0.1:8790/v1\n";
        let mut lineas = lineas_con_salto(texto);
        assert_eq!(
            actualizar_puerto(&mut lineas, &puerto),
            ["puerto 8790 → 8930"]
        );
        assert_eq!(lineas.concat(), texto.replacen(":8790", ":8930", 1));
        assert_eq!(actualizar_puerto(&mut lineas, &puerto).len(), 0);
    }

    fn catalogo_desde(valor: &Value) -> Catalogo {
        valor
            .as_object()
            .into_iter()
            .flatten()
            .filter_map(|(k, v)| v.as_object().map(|m| (k.clone(), m.clone())))
            .collect()
    }

    #[test]
    fn ventana_respeta_precedencia_y_respaldo() {
        let spec = json!({"ventana_harness": 131_072, "contexto": 262_144});
        assert_eq!(
            ventana(spec.as_object().unwrap()),
            131_072,
            "ventana_harness"
        );
        let spec = json!({"ventana_harness": 0, "contexto": 65_536.9});
        assert_eq!(
            ventana(spec.as_object().unwrap()),
            65_536,
            "cero cae a contexto truncado"
        );
        let spec = json!({});
        assert_eq!(ventana(spec.as_object().unwrap()), 32_768, "defecto 32768");
        let spec = json!({"contexto": "invalido"});
        assert_eq!(
            ventana(spec.as_object().unwrap()),
            32_768,
            "no numérico cae a 32768"
        );
    }

    #[test]
    fn actualizar_name_y_attachment_no_corrompe_segundo_modelo() {
        let yaml = "\
custom_provider:
  local:
    models:
      alfa:
        reasoning: true
        limit:
          context: 16384
          output: 16384
        tool_call: true
      beta:
        reasoning: true
        limit:
          context: 32768
          output: 32768
        tool_call: true
";
        let cat = catalogo_desde(&json!({
            "alfa": {"nombre": "Org/Alfa", "contexto": 65_536},
            "beta": {"nombre": "Org/Beta", "contexto": 32_768, "vision": true}
        }));
        let mut lineas = lineas_con_salto(yaml);
        let cambios = actualizar_existentes(&mut lineas, &cat);
        assert!(
            cambios.iter().any(|c| c == "beta: visión declarada"),
            "declara visión en beta"
        );
        let texto = lineas.concat();
        assert!(
            texto.contains("      alfa:\n        name: \"Org/Alfa\"\n        reasoning: true\n"),
            "name se inserta justo tras el id"
        );
        assert!(
            texto.contains(
                "        tool_call: true\n        attachment: true\n        modalities:\n"
            ),
            "attachment queda al final del bloque de beta, sin desplazar índices"
        );
    }

    #[test]
    fn local_sin_models_no_invade_otro_proveedor() {
        let yaml = "\
custom_provider:
  local:
    enabled: true
  otro:
    enabled: true
    models:
      externo:
        reasoning: true
";
        let cat = catalogo_desde(&json!({"qwen4-35b-a3b": {"contexto": 65_536}}));
        assert_eq!(
            aplicar(yaml, &cat, &de_fabrica(), Some(&Map::new())),
            ResultadoEdicion::FaltaBloqueModels,
            "rechaza sin tocar el bloque models de otro proveedor"
        );
    }

    #[test]
    fn aplicar_garantiza_salto_final_tras_comentario() {
        let cat = catalogo_desde(&json!({"qwen4-35b-a3b": {"contexto": 65_536}}));
        let ResultadoEdicion::Editado {
            nuevo, descuadran, ..
        } = aplicar(
            "custom_provider:\n# fin",
            &cat,
            &de_fabrica(),
            Some(&Map::new()),
        )
        else {
            panic!("se esperaba edición al añadir el proveedor local");
        };
        assert!(
            nuevo.contains("\n  local:\n"),
            "el proveedor local empieza en su propia línea"
        );
        assert!(descuadran.is_empty(), "sin modelos sin declarar");
        assert!(
            modelos_declarados(&lineas_con_salto(&nuevo)).contains("qwen4-35b-a3b"),
            "el modelo queda declarado bajo local"
        );
    }

    #[test]
    fn aplicar_es_idempotente_en_segunda_pasada() {
        let yaml = "custom_provider:\nprovider:\n";
        let cat = catalogo_desde(&json!({
            "qwen4-35b-a3b": {"nombre": "Qwen/Qwen4", "ventana_harness": 131_072},
            "bonsai2-27b": {"nombre": "Prism/Bonsai2", "contexto": 65_536, "vision": true}
        }));
        let ResultadoEdicion::Editado {
            nuevo, descuadran, ..
        } = aplicar(yaml, &cat, &de_fabrica(), Some(&Map::new()))
        else {
            panic!("se esperaba edición en la primera pasada");
        };
        assert!(descuadran.is_empty(), "todos los modelos declarados");
        assert_eq!(
            aplicar(&nuevo, &cat, &de_fabrica(), Some(&Map::new())),
            ResultadoEdicion::SinCambios,
            "segunda pasada sin cambios"
        );
    }
}
