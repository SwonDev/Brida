//! La tabla de fabricantes (`gestor_modelos/fabricantes.py`): el identificador estable, su nombre
//! en español y los alias que reconoce el analizador de consultas.

use std::sync::LazyLock;

use regex::Regex;

use super::ESPACIO;

/// `FABRICANTES`: `(id, nombre, orgs de Hugging Face, alias)` en el orden de la tabla.
const FABRICANTES: [(&str, &str, &[&str], &[&str]); 20] = [
    (
        "qwen",
        "Qwen (Alibaba)",
        &["qwen"],
        &["qwen", "alibaba qwen"],
    ),
    ("meta", "Meta", &["meta-llama", "meta"], &["meta", "llama"]),
    (
        "mistral",
        "Mistral",
        &["mistralai", "mistral-common"],
        &["mistral", "mixtral"],
    ),
    ("google", "Google", &["google"], &["google", "gemma"]),
    ("deepseek", "DeepSeek", &["deepseek-ai"], &["deepseek"]),
    (
        "tencent",
        "Tencent (Hy4/Hunyuan)",
        &["tencent", "tencent-hunyuan", "tencentcloud"],
        &["tencent", "hy", "hy4", "hunyuan", "hy4-flash"],
    ),
    ("openai", "OpenAI", &["openai"], &["openai", "gpt"]),
    (
        "microsoft",
        "Microsoft",
        &["microsoft"],
        &["microsoft", "phi"],
    ),
    (
        "black-forest-labs",
        "Black Forest Labs",
        &["black-forest-labs"],
        &["black forest"],
    ),
    (
        "stability",
        "Stability AI",
        &["stabilityai", "stability-ai"],
        &["stability"],
    ),
    (
        "alibaba",
        "Alibaba (Wan)",
        &["alibaba"],
        &["alibaba", "wan"],
    ),
    (
        "minimax",
        "MiniMax",
        &["minimax-ai", "minimax"],
        &["minimax", "abab"],
    ),
    ("nvidia", "NVIDIA", &["nvidia"], &["nvidia"]),
    ("apple", "Apple", &["apple"], &["apple"]),
    ("ibm", "IBM", &["ibm"], &["ibm", "granite"]),
    (
        "moonshot",
        "Moonshot AI",
        &["moonshot-ai"],
        &["moonshot", "kimi"],
    ),
    ("zhipu", "Zhipu AI", &["zhipuai"], &["zhipu", "glm"]),
    ("baidu", "Baidu", &["baidu"], &["baidu", "ernie"]),
    ("liquidai", "Liquid AI", &["liquidai"], &["liquidai", "lfm"]),
    (
        "inkling",
        "Inkling (Osaurus)",
        &["inkling"],
        &["inkling", "osaurus"],
    ),
];

/// Un alias con su fabricante y la expresión que lo busca en una consulta.
pub(super) struct Alias {
    pub(super) texto: &'static str,
    pub(super) fabricante: &'static str,
    pub(super) patron: Regex,
}

/// `aliases_ordenados()` con `regex_alias(alias)` y `fabricante_por_alias(alias)`: los largos
/// primero. Python ordena un `set`, así que el orden entre alias de la misma longitud cambia de
/// una ejecución a otra; quien los recorre trata ese empate (ver `analizar`).
pub(super) static ALIAS: LazyLock<Option<Vec<Alias>>> = LazyLock::new(|| {
    let mut lista: Vec<Alias> = FABRICANTES
        .iter()
        .flat_map(|(id, _, _, alias)| alias.iter().map(move |a| (*a, *id)))
        .map(|(texto, fabricante)| {
            Some(Alias {
                texto,
                fabricante,
                patron: patron_alias(texto)?,
            })
        })
        .collect::<Option<_>>()?;
    lista.sort_by_key(|a| std::cmp::Reverse(a.texto.chars().count()));
    Some(lista)
});

/// `regex_alias(alias)`: el alias con sufijo de versión («Qwen3», «Llama3.2»); cada espacio casa
/// uno o más espacios.
fn patron_alias(alias: &str) -> Option<Regex> {
    let cuerpo: Vec<String> = alias.split(' ').map(regex::escape).collect();
    let cuerpo = cuerpo.join(&format!("{ESPACIO}+"));
    Regex::new(&format!(r"(?i)\b{cuerpo}(?:(?:[.\-_]|\d)[a-z0-9.\-_]*)?\b")).ok()
}

/// `nombre_de(id)`.
pub(super) fn nombre_de(id: &str) -> Option<&'static str> {
    FABRICANTES
        .iter()
        .find(|(clave, _, _, _)| *clave == id)
        .map(|(_, nombre, _, _)| *nombre)
}

/// `id in tabla()`.
pub(super) fn existe(id: &str) -> bool {
    nombre_de(id).is_some()
}

/// `fabricante_de(repo)`: la org de la tabla si el repo la trae; si no, el primer alias (en el orden
/// de la tabla) que casa con un token del nombre. Los empaquetadores (`ORGS_PACKERS`) no están en la
/// tabla de orgs, así que su repo pasa directamente a los tokens.
pub(in crate::app) fn fabricante_de(repo: &str) -> Option<&'static str> {
    let (origen, nombre) = repo.split_once('/').unwrap_or((repo, repo));
    if repo.contains('/') {
        let origen = origen.to_lowercase();
        let directa = FABRICANTES
            .iter()
            .find(|(_, _, orgs, _)| orgs.contains(&origen.as_str()));
        if let Some((id, _, _, _)) = directa {
            return Some(id);
        }
    }
    token_en_nombre(nombre)
}

/// `_token_en_nombre(nombre)` con `_ALIAS_TOKEN_INDEX`. Este índice deja fuera los alias con espacio
/// o guion, que nunca casan con un token de `[a-z0-9]`: recorrer todos da lo mismo.
fn token_en_nombre(nombre: &str) -> Option<&'static str> {
    // `_tokens`: los tramos de `[a-z0-9]` del nombre en minúsculas. Lo único que pasa a ASCII al
    // bajar es ASCII, el signo de kelvin y la `İ`, igual en las dos tablas de Unicode.
    let minusculas = nombre.to_lowercase();
    let tokens: Vec<&str> = minusculas
        .split(|c: char| !(c.is_ascii_lowercase() || c.is_ascii_digit()))
        .filter(|t| !t.is_empty())
        .collect();
    FABRICANTES
        .iter()
        .flat_map(|(id, _, _, alias)| alias.iter().map(move |a| (*a, *id)))
        .find(|(alias, _)| tokens.iter().any(|t| casa_token(t, alias)))
        .map(|(_, id)| id)
}

/// `_alias_casa_token(token, alias)`: exacto, o seguido de una cifra («qwen3» → «qwen»).
fn casa_token(token: &str, alias: &str) -> bool {
    token == alias
        || token
            .strip_prefix(alias)
            .is_some_and(|resto| resto.starts_with(|c: char| c.is_ascii_digit()))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_alias_casan_con_version_y_sin_prefijos() {
        let buscar = |alias: &str, texto: &str| {
            ALIAS
                .iter()
                .flatten()
                .find(|a| a.texto == alias)
                .and_then(|a| a.patron.find(texto))
                .map(|m| m.as_str().to_owned())
        };
        assert_eq!(
            buscar("qwen", "un Qwen2.5-7B ya"),
            Some("Qwen2.5-7B".into())
        );
        assert_eq!(buscar("hy", "Hyperion"), None);
        assert_eq!(
            buscar("black forest", "black \t forest"),
            Some("black \t forest".into())
        );
        assert_eq!(buscar("llama", "llamas"), None);
        assert_eq!(
            ALIAS.iter().flatten().next().map(|a| a.texto),
            Some("alibaba qwen")
        );
        assert_eq!(nombre_de("qwen"), Some("Qwen (Alibaba)"));
        assert!(existe("black-forest-labs") && !existe("Qwen"));
    }

    #[test]
    fn el_fabricante_sale_de_la_org_o_del_nombre() {
        assert_eq!(fabricante_de("Qwen/Qwen3.5-0.8B"), Some("qwen"));
        assert_eq!(fabricante_de("meta-llama/Llama-3.2"), Some("meta"));
        assert_eq!(fabricante_de("org/modelo-desconocido-xyz"), None);
        assert_eq!(fabricante_de("mlx-community/Llama-3.2-3B"), Some("meta"));
        assert_eq!(fabricante_de("mlx-community/Qwen"), Some("qwen"));
        assert_eq!(fabricante_de("bartowski/hy4-flash"), Some("tencent"));
        assert_eq!(fabricante_de("x/hy-flash"), Some("tencent"));
        assert_eq!(fabricante_de("x/hyperion"), None);
        assert_eq!(fabricante_de("gemma2-9b"), Some("google"));
        assert_eq!(fabricante_de("a/b/llama3"), Some("meta"));
        // El orden es el de los alias: «llama» va antes que «mistral».
        assert_eq!(fabricante_de("x/mistral-llama"), Some("meta"));
        assert_eq!(fabricante_de("x/black-forest"), None);
    }
}
